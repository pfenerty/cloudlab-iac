package box

import (
	"os"
	"strings"
	"testing"
	"time"
)

func TestIdleParsers(t *testing.T) {
	if n, ok := uptimeSeconds("43210.57 1000.0\n"); !ok || n != 43210 {
		t.Errorf("uptime %d %v", n, ok)
	}
	if !loadBusy("0.10 0.31 0.05 1/100 1") || loadBusy("0.90 0.30 0.05 1/100 1") {
		t.Error("loadBusy")
	}
	ps := `   1    -1 ?        systemd
 500   500 pts/0    zsh
 600   700 pts/1    -bash
 700   700 pts/1    sudo
`
	if foregroundBusy(ps) {
		t.Error("shells and sudo at a prompt counted as busy")
	}
	if !foregroundBusy(ps + " 800   800 pts/2    vim\n") {
		t.Error("vim in the foreground didn't count")
	}
	if !foregroundBusy(" 900 900 pts/3 tmux: server\n") {
		t.Error("a command with a space didn't count")
	}
	if sumTimes("  12\n 30\n") != 42 || sumTimes("") != 0 {
		t.Error("sumTimes")
	}
}

func idleBox(t *testing.T) *fakeBox {
	f := newFakeBox(t, root).withConfig(sampleConfig(t)) // idle 30 min, 12 h cap
	f.file("/proc/uptime", "3600.00 100.00\n", 0o644)
	f.file("/proc/loadavg", "0.00 0.01 0.00 1/100 1\n", 0o644)
	f.answer("pgrep -f /bin/teleport exec$", "", errExit1)
	f.answer("ps -C claude -o times=", "", errExit1)
	if err := os.MkdirAll(f.Path("/run"), 0o755); err != nil {
		t.Fatal(err)
	}
	return f
}

func TestIdleCountsAndPowersOff(t *testing.T) {
	f := idleBox(t)
	f.file(idleCountFile, "4\n", 0o644)
	f.main("devbox-idle")
	if f.read(idleCountFile) != "5\n" || f.ran("shutdown -h now") || !f.ran("logger -t devbox-idle idle check 5") {
		t.Errorf("count %q runs %v", f.read(idleCountFile), f.runs)
	}
	f.main("devbox-idle")
	if !f.ran("shutdown -h now") || !f.ran("logger -t devbox-idle idle for 30 minutes, powering off") {
		t.Errorf("runs %v", f.runs)
	}
}

func TestIdleBusy(t *testing.T) {
	for name, setup := range map[string]func(f *fakeBox){
		"login session":      func(f *fakeBox) { f.answer("who", "dev pts/0 2026-12-26 12:00\n", nil) },
		"teleport session":   func(f *fakeBox) { f.answer("pgrep -f /bin/teleport exec$", "123\n", nil) },
		"load":               func(f *fakeBox) { f.file("/proc/loadavg", "0.1 0.5 0.1 1/1 1\n", 0o644) },
		"keepalive":          func(f *fakeBox) { f.file(keepaliveFile, "", 0o644) },
		"foreground program": func(f *fakeBox) { f.answer("ps -e -o pgid=,tpgid=,tty=,comm=", "5 5 pts/0 make\n", nil) },
		"claude":             func(f *fakeBox) { f.answer("ps -C claude -o times=", "100\n", nil) },
	} {
		t.Run(name, func(t *testing.T) {
			f := idleBox(t)
			f.file(idleCountFile, "5\n", 0o644)
			setup(f)
			f.main("devbox-idle")
			if f.read(idleCountFile) != "0\n" || f.ran("shutdown -h now") || !f.ran("logger -t devbox-idle busy: "+name) {
				t.Errorf("count %q runs %v", f.read(idleCountFile), f.runs)
			}
		})
	}
}

func TestIdleStaleKeepaliveAndCap(t *testing.T) {
	f := idleBox(t)
	f.file(keepaliveFile, "", 0o644)
	old := f.Now().Add(-5 * time.Hour)
	setMtime(t, f.Path(keepaliveFile), old)
	f.main("devbox-idle")
	if f.read(idleCountFile) != "1\n" {
		t.Errorf("a 5-hour-old keepalive counted: %q", f.read(idleCountFile))
	}

	f = idleBox(t)
	f.file("/proc/uptime", "43201.00 1.0\n", 0o644)
	f.answer("who", "dev pts/0\n", nil)
	f.main("devbox-idle")
	if !f.ran("logger -t devbox-idle max uptime reached, powering off") || !f.ran("shutdown -h now") {
		t.Errorf("runs %v", f.runs)
	}
}

func TestIdleClaudeCPU(t *testing.T) {
	f := idleBox(t)
	f.file(idleCPUFile, "100\n", 0o644)
	f.answer("ps -C claude -o times=", "101\n", nil)
	f.main("devbox-idle")
	if strings.Contains(strings.Join(f.runs, ";"), "busy: claude") {
		t.Errorf("1 s of CPU counted as busy: %v", f.runs)
	}
	if f.read(idleCPUFile) != "101\n" {
		t.Errorf("cpu file %q", f.read(idleCPUFile))
	}
}

func setMtime(t *testing.T, path string, at time.Time) {
	t.Helper()
	if err := os.Chtimes(path, at, at); err != nil {
		t.Fatal(err)
	}
}
