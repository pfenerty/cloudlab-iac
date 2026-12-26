package cli

import (
	"bytes"
	"context"
	"errors"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/pfenerty/cloudlab-iac/internal/cloud"
	"github.com/pfenerty/cloudlab-iac/internal/config"
)

type fakeCloud struct {
	status   string
	template string
	cfg      *config.Config
	disk     *cloud.Disk
	calls    []string
}

func (f *fakeCloud) call(s string) { f.calls = append(f.calls, s) }

func (f *fakeCloud) InstanceStatus(context.Context) (string, error) { return f.status, nil }
func (f *fakeCloud) LatestTemplate(context.Context) (string, error) { return f.template, nil }
func (f *fakeCloud) TemplateConfig(_ context.Context, t string) (*config.Config, error) {
	f.call("config " + t)
	return f.cfg, nil
}
func (f *fakeCloud) CreateInstance(_ context.Context, t string) error {
	f.call("create " + t)
	f.status = "RUNNING"
	return nil
}
func (f *fakeCloud) DeleteInstance(context.Context) error {
	f.call("delete")
	f.status = ""
	return nil
}
func (f *fakeCloud) Disk(_ context.Context, name string) (*cloud.Disk, error) {
	f.call("disk " + name)
	if f.disk == nil || f.disk.Name != name {
		return nil, errors.New("not found")
	}
	return f.disk, nil
}
func (f *fakeCloud) Snapshot(_ context.Context, disk, snap string) error {
	f.call("snapshot " + disk + " " + snap)
	return nil
}

type fakeTeleport struct {
	loggedIn bool
	online   bool
	// probeFails is how many probes fail before one succeeds; -1: all.
	probeFails int
	probes     int
	runs       [][]string
	runErr     error
	execs      [][]string
}

func (f *fakeTeleport) LoggedIn(context.Context) bool { return f.loggedIn }
func (f *fakeTeleport) NodeOnline(context.Context, string) (bool, error) {
	return f.online, nil
}
func (f *fakeTeleport) Probe(context.Context, string, string) error {
	f.probes++
	if f.probeFails < 0 || f.probes <= f.probeFails {
		return errors.New("connection refused")
	}
	return nil
}
func (f *fakeTeleport) Run(_ context.Context, args ...string) error {
	f.runs = append(f.runs, args)
	return f.runErr
}
func (f *fakeTeleport) Exec(args ...string) error {
	f.execs = append(f.execs, args)
	return nil
}

type harness struct {
	app      *App
	cloud    *fakeCloud
	tp       *fakeTeleport
	out, err bytes.Buffer
	missing  map[string]bool
}

func newHarness() *harness {
	h := &harness{
		cloud:   &fakeCloud{template: "devbox-20261226000000000000000001"},
		tp:      &fakeTeleport{loggedIn: true},
		missing: map[string]bool{},
	}
	h.app = &App{
		Settings: SettingsFromEnv(func(string) string { return "" }),
		Version:  "test",
		Cloud:    func(context.Context) (cloud.Cloud, error) { return h.cloud, nil },
		Teleport: h.tp,
		LookPath: func(s string) (string, error) {
			if h.missing[s] {
				return "", errors.New("not found")
			}
			return "/bin/" + s, nil
		},
		ReadFile:      ReadFileOrStdin(strings.NewReader("")),
		Out:           &h.out,
		Err:           &h.err,
		Sleep:         func(time.Duration) {},
		Now:           func() time.Time { return time.Date(2026, 12, 26, 9, 30, 0, 0, time.UTC) },
		ProbeAttempts: 3,
		ProbeInterval: 10 * time.Second,
	}
	return h
}

func (h *harness) run(args ...string) int { return h.app.Run(context.Background(), args) }

func TestUpCreatesWhenAbsent(t *testing.T) {
	h := newHarness()
	h.tp.probeFails = 1
	if code := h.run("up"); code != 0 {
		t.Fatalf("exit %d: %s", code, h.err.String())
	}
	if got := strings.Join(h.cloud.calls, ";"); got != "create devbox-20261226000000000000000001" {
		t.Errorf("cloud calls: %s", got)
	}
	if h.tp.probes != 2 {
		t.Errorf("probes = %d, want 2", h.tp.probes)
	}
	want := []string{"ssh", "dev@devbox", "sudo", "/usr/local/sbin/devbox-check", "--wait"}
	if len(h.tp.runs) != 1 || strings.Join(h.tp.runs[0], " ") != strings.Join(want, " ") {
		t.Errorf("runs = %v, want %v", h.tp.runs, want)
	}
}

func TestUpReplacesStopped(t *testing.T) {
	h := newHarness()
	h.cloud.status = "TERMINATED"
	if code := h.run("up"); code != 0 {
		t.Fatalf("exit %d: %s", code, h.err.String())
	}
	if got := strings.Join(h.cloud.calls, ";"); got != "delete;create devbox-20261226000000000000000001" {
		t.Errorf("cloud calls: %s", got)
	}
	if !strings.Contains(h.out.String(), "devbox is TERMINATED; replacing it") {
		t.Errorf("out: %s", h.out.String())
	}
}

func TestUpKeepsRunning(t *testing.T) {
	h := newHarness()
	h.cloud.status = "RUNNING"
	if code := h.run("up", "--repo", "pfenerty/ocidex"); code != 0 {
		t.Fatalf("exit %d: %s", code, h.err.String())
	}
	if len(h.cloud.calls) != 0 {
		t.Errorf("cloud calls: %v", h.cloud.calls)
	}
	if len(h.tp.runs) != 2 || strings.Join(h.tp.runs[1], " ") != "ssh -A dev@devbox devbox-repo pfenerty/ocidex" {
		t.Errorf("runs = %v", h.tp.runs)
	}
}

func TestUpNoTemplate(t *testing.T) {
	h := newHarness()
	h.cloud.template = ""
	if code := h.run("up"); code != 1 || !strings.Contains(h.err.String(), "apply the workspace first") {
		t.Fatalf("exit %d: %s", code, h.err.String())
	}
}

func TestUpTimesOut(t *testing.T) {
	h := newHarness()
	h.tp.probeFails = -1
	code := h.run("up")
	if code != 1 || h.tp.probes != 3 {
		t.Fatalf("exit %d after %d probes", code, h.tp.probes)
	}
	for _, want := range []string{"after 30s", "connection refused", "get-serial-port-output devbox --zone us-central1-a --project pfenerty-cloudlab"} {
		if !strings.Contains(h.err.String(), want) {
			t.Errorf("stderr lacks %q: %s", want, h.err.String())
		}
	}
}

func TestUpCheckFails(t *testing.T) {
	h := newHarness()
	h.tp.runErr = errors.New("boom")
	if code := h.run("up", "--repo=pfenerty/ocidex"); code != 1 {
		t.Fatalf("exit %d", code)
	}
	if len(h.tp.runs) != 1 {
		t.Errorf("repo ran after a failed check: %v", h.tp.runs)
	}
}

func TestUpBadArgs(t *testing.T) {
	for _, args := range [][]string{{"up", "--repo"}, {"up", "--repo", "not a repo"}, {"up", "extra"}} {
		h := newHarness()
		if code := h.run(args...); code != 2 {
			t.Errorf("%v: exit %d, want 2", args, code)
		}
		if len(h.cloud.calls) != 0 {
			t.Errorf("%v: cloud calls %v", args, h.cloud.calls)
		}
	}
}

func TestPreflight(t *testing.T) {
	h := newHarness()
	h.missing["tsh"] = true
	if code := h.run("up"); code != 1 || !strings.Contains(h.err.String(), "not on PATH: tsh") {
		t.Errorf("exit %d: %s", code, h.err.String())
	}
	h = newHarness()
	h.tp.loggedIn = false
	if code := h.run("status"); code != 1 || !strings.Contains(h.err.String(), "tsh login") {
		t.Errorf("exit %d: %s", code, h.err.String())
	}
	// down and snapshot need no Teleport login.
	h = newHarness()
	h.tp.loggedIn = false
	if code := h.run("down"); code != 0 {
		t.Errorf("down: exit %d: %s", code, h.err.String())
	}
}

func TestDown(t *testing.T) {
	h := newHarness()
	h.cloud.status = "RUNNING"
	if code := h.run("down"); code != 0 || strings.Join(h.cloud.calls, ";") != "delete" {
		t.Fatalf("exit %d, calls %v", code, h.cloud.calls)
	}
	h = newHarness()
	if code := h.run("down"); code != 0 || len(h.cloud.calls) != 0 || !strings.Contains(h.out.String(), "doesn't exist") {
		t.Fatalf("exit %d, calls %v, out %s", code, h.cloud.calls, h.out.String())
	}
}

func TestStatusDataDisk(t *testing.T) {
	// Without a devbox-config in the template: <name>-userdata.
	h := newHarness()
	h.cloud.disk = &cloud.Disk{Name: "devbox-userdata", SizeGB: 100, Users: []string{"devbox"}}
	h.tp.online = true
	if code := h.run(); code != 0 {
		t.Fatalf("exit %d: %s", code, h.err.String())
	}
	for _, want := range []string{"VM:        devbox (none)", "Data disk: devbox-userdata 100 GB, attached to: devbox", "Teleport:  online"} {
		if !strings.Contains(h.out.String(), want) {
			t.Errorf("status lacks %q:\n%s", want, h.out.String())
		}
	}
	// With one: its data_disk.
	h = newHarness()
	h.cloud.cfg = &config.Config{DataDisk: "devbox-other"}
	h.cloud.disk = &cloud.Disk{Name: "devbox-other", SizeGB: 50}
	h.run("status")
	if !strings.Contains(h.out.String(), "Data disk: devbox-other 50 GB") {
		t.Errorf("status:\n%s", h.out.String())
	}
	// DEVBOX_DATA_DISK wins, without reading the template.
	h = newHarness()
	h.app.Settings.DataDisk = "mine"
	h.cloud.disk = &cloud.Disk{Name: "mine", SizeGB: 1}
	h.run("status")
	if strings.Contains(strings.Join(h.cloud.calls, ";"), "config") || !strings.Contains(h.out.String(), "Data disk: mine") {
		t.Errorf("calls %v, status:\n%s", h.cloud.calls, h.out.String())
	}
}

func TestSnapshot(t *testing.T) {
	h := newHarness()
	if code := h.run("snapshot"); code != 0 {
		t.Fatalf("exit %d: %s", code, h.err.String())
	}
	last := h.cloud.calls[len(h.cloud.calls)-1]
	if last != "snapshot devbox-userdata devbox-userdata-manual-20261226-093000" {
		t.Errorf("last call %q", last)
	}
}

func TestSSHAndAdmin(t *testing.T) {
	h := newHarness()
	h.run("ssh", "-L", "8080:localhost:8080")
	h.run("admin")
	want := []string{"ssh -L 8080:localhost:8080 dev@devbox", "ssh devbox-admin@devbox"}
	for i, w := range want {
		if strings.Join(h.tp.execs[i], " ") != w {
			t.Errorf("exec %d = %v, want %s", i, h.tp.execs[i], w)
		}
	}
}

func TestRepoValidates(t *testing.T) {
	h := newHarness()
	if code := h.run("repo", "a;rm -rf /"); code != 2 || len(h.tp.runs) != 0 {
		t.Errorf("exit %d, runs %v", code, h.tp.runs)
	}
}

func TestUnknownCommand(t *testing.T) {
	h := newHarness()
	if code := h.run("frobnicate"); code != 2 || !strings.Contains(h.err.String(), "devbox up") {
		t.Errorf("exit %d: %s", code, h.err.String())
	}
}

func TestConfigValidate(t *testing.T) {
	h := newHarness()
	if code := h.run("config", "validate", "--strict", "../config/testdata/sample.json"); code != 0 {
		t.Fatalf("exit %d: %s", code, h.err.String())
	}
	if !strings.Contains(h.out.String(), "2 agent identities") {
		t.Errorf("out: %s", h.out.String())
	}
	b, err := os.ReadFile("../config/testdata/sample.json")
	if err != nil {
		t.Fatal(err)
	}
	h = newHarness()
	h.app.ReadFile = ReadFileOrStdin(strings.NewReader(strings.Replace(string(b), `"version": 1`, `"version": 9`, 1)))
	if code := h.run("config", "validate", "-"); code != 1 || !strings.Contains(h.err.String(), "version 9") {
		t.Errorf("exit %d: %s", code, h.err.String())
	}
}

func TestConfigShowWithoutContract(t *testing.T) {
	h := newHarness()
	if code := h.run("config", "show"); code != 1 || !strings.Contains(h.err.String(), "has no devbox-config") {
		t.Errorf("exit %d: %s", code, h.err.String())
	}
}
