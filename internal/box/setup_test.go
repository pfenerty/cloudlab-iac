package box

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"
)

// The Go renderer must match Terraform's agent-access.md.tftpl
// (scripts/check-devbox-config refreshes the golden copies).
func TestAccessSummaryMatchesTerraform(t *testing.T) {
	cfg := sampleConfig(t)
	for _, name := range cfg.AgentNames() {
		want, err := os.ReadFile("testdata/access-" + name + ".md")
		if err != nil {
			t.Fatal(err)
		}
		got, err := AccessSummary(cfg, name)
		if err != nil {
			t.Fatal(err)
		}
		if got != string(want) {
			t.Errorf("%s: Go render differs from Terraform's.\n--- got\n%s\n--- want\n%s", name, got, want)
		}
	}
}

func TestSetupFromFile(t *testing.T) {
	f := newFakeBox(t, root)
	// A summary of an identity that's gone is removed.
	f.file("/etc/devbox/agent-access/old.md", "stale", 0o644)
	if code := f.main("devbox-setup", "--from", "../config/testdata/sample.json"); code != 0 {
		t.Fatalf("exit %d: %s", code, f.err.String())
	}
	sample, _ := os.ReadFile("../config/testdata/sample.json")
	if f.read(ConfigPath) != string(sample) {
		t.Error("config.json isn't the document")
	}
	if got := f.read("/etc/devbox/agent-main-gcp-credentials.json"); got != `{"type": "external_account"}` && !strings.Contains(got, "external_account") {
		t.Errorf("credentials %q", got)
	}
	if !strings.Contains(f.read(devCredentialsPath), "external_account") {
		t.Error("dev's credentials missing")
	}
	md := f.read("/etc/devbox/agent-access/main.md")
	var hook struct {
		Out struct {
			Event   string `json:"hookEventName"`
			Context string `json:"additionalContext"`
		} `json:"hookSpecificOutput"`
	}
	if err := json.Unmarshal([]byte(f.read("/etc/devbox/agent-access/main.json")), &hook); err != nil {
		t.Fatal(err)
	}
	if hook.Out.Event != "SessionStart" || hook.Out.Context != md {
		t.Errorf("hook %+v", hook.Out)
	}
	if _, err := os.Stat(f.Path("/etc/devbox/agent-access/old.md")); err == nil {
		t.Error("left a removed identity's summary")
	}
	for _, p := range []string{ConfigPath, "/etc/devbox/agent-access/main.md"} {
		if fi, _ := os.Stat(f.Path(p)); fi.Mode().Perm() != 0o644 {
			t.Errorf("%s mode %v", p, fi.Mode())
		}
	}
}

func TestSetupFromMetadata(t *testing.T) {
	sample, _ := os.ReadFile("../config/testdata/sample.json")
	var flavor string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		flavor = r.Header.Get("Metadata-Flavor")
		if !strings.HasSuffix(r.URL.Path, "/instance/attributes/devbox-config") {
			http.NotFound(w, r)
			return
		}
		w.Write(sample)
	}))
	defer srv.Close()
	f := newFakeBox(t, root)
	// Send the metadata host to the test server.
	f.HTTP = &http.Client{Transport: rewriteHost{srv.URL[len("http://"):]}, Timeout: 5 * time.Second}
	if code := f.main("devbox-setup"); code != 0 {
		t.Fatalf("exit %d: %s", code, f.err.String())
	}
	if flavor != "Google" || f.read(ConfigPath) != string(sample) {
		t.Errorf("flavor %q", flavor)
	}
}

func TestSetupRefusesBadDocument(t *testing.T) {
	f := newFakeBox(t, root)
	f.file("/tmp/bad.json", `{"version": 2}`, 0o644)
	if code := f.main("devbox-setup", "--from", f.Path("/tmp/bad.json")); code != 1 || !strings.Contains(f.err.String(), "version 2") {
		t.Errorf("exit %d: %s", code, f.err.String())
	}
	if _, err := os.Stat(f.Path(ConfigPath)); err == nil {
		t.Error("wrote a config it refused")
	}
}

type rewriteHost struct{ host string }

func (r rewriteHost) RoundTrip(req *http.Request) (*http.Response, error) {
	req = req.Clone(req.Context())
	req.URL.Host = r.host
	return http.DefaultTransport.RoundTrip(req)
}

func TestSessionContext(t *testing.T) {
	f := newFakeBox(t, agentMain)
	f.file("/etc/devbox/agent-access/main.json", `{"hookSpecificOutput":{}}`+"\n", 0o644)
	f.main("claude-session-context")
	if f.out.String() != `{"hookSpecificOutput":{}}`+"\n" {
		t.Errorf("agent: %q", f.out.String())
	}

	f = newFakeBox(t, agentMain)
	f.main("claude-session-context")
	if !strings.Contains(f.out.String(), "Its access summary (/etc/devbox/agent-access/main.json) is missing") {
		t.Errorf("agent, no summary: %s", f.out.String())
	}

	f = newFakeBox(t, dev)
	f.main("claude-session-context")
	var out map[string]any
	if err := json.Unmarshal(f.out.Bytes(), &out); err != nil || out["systemMessage"] == nil {
		t.Errorf("dev: %v %s", err, f.out.String())
	}

	f = newFakeBox(t, root)
	if f.main("claude-session-context"); f.out.Len() != 0 {
		t.Errorf("root: %s", f.out.String())
	}
}

func TestDevClaude(t *testing.T) {
	f := newFakeBox(t, dev)
	f.answer("git rev-parse --show-toplevel", "/home/dev/code/app\n", nil)
	f.main("claude", "--resume")
	if strings.Join(f.execArgv, " ") != "devbox-agent -C /home/dev/code/app claude --resume" {
		t.Errorf("argv %v", f.execArgv)
	}
	f = newFakeBox(t, dev)
	f.answer("git rev-parse --show-toplevel", "", errExit1)
	if code := f.main("claude"); code != 1 || f.execArgv != nil || !strings.Contains(f.err.String(), "devbox-agent --list") {
		t.Errorf("exit %d: %s", code, f.err.String())
	}
}

func TestAgentSecret(t *testing.T) {
	f := newFakeBox(t, agentMain).withConfig(sampleConfig(t))
	f.main("devbox-agent-secret", "claude-oauth-token")
	if strings.Join(f.execArgv, " ") != "gcloud secrets versions access latest --quiet --secret=claude-oauth-token --project=example-project" {
		t.Errorf("argv %v", f.execArgv)
	}
	if !contains(f.execEnv, "CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE=/etc/devbox/agent-main-gcp-credentials.json") {
		t.Errorf("env %v", f.execEnv)
	}
	if code := newFakeBox(t, dev).withConfig(sampleConfig(t)).main("devbox-agent-secret", "x"); code != 2 {
		t.Errorf("dev: exit %d", code)
	}
}

func TestDotfiles(t *testing.T) {
	f := newFakeBox(t, dev).withConfig(sampleConfig(t))
	if code := f.main("devbox-dotfiles"); code != 0 || !f.ran("chezmoi init --apply --force git@github.com:example/dotfiles.git") {
		t.Errorf("exit %d runs %v", code, f.runs)
	}
	// Once per data disk, unless forced.
	f = newFakeBox(t, dev).withConfig(sampleConfig(t))
	f.file("/home/dev/.local/share/chezmoi/.git/HEAD", "", 0o644)
	if f.main("devbox-dotfiles"); len(f.runs) != 0 {
		t.Errorf("ran %v", f.runs)
	}
	// Without a forwarded agent: say how, don't fail.
	f = newFakeBox(t, dev).withConfig(sampleConfig(t))
	f.answer("ssh-add -l", "", errExit1)
	if code := f.main("devbox-dotfiles"); code != 0 || f.ran("chezmoi init --apply --force git@github.com:example/dotfiles.git") ||
		!strings.Contains(f.err.String(), "need your SSH agent") {
		t.Errorf("exit %d: %s", code, f.err.String())
	}
}
