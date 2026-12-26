package box

import (
	"os"
	"strings"
	"testing"
)

func TestCleanAgentEnv(t *testing.T) {
	env := cleanAgentEnv([]string{
		"PATH=/flox/bin:" + AgentBinDir + ":/usr/bin",
		"KUBECONFIG=/x", "GOOGLE_APPLICATION_CREDENTIALS=/x", "CLOUDSDK_AUTH_ACCESS_TOKEN_FILE=/x",
		"CLOUDSDK_CORE_PROJECT=p", "CLOUDSDK_CONFIG=/x", "GH_TOKEN=t", "GITHUB_TOKEN=t",
		"GIT_CONFIG_COUNT=1", "GIT_CONFIG_KEY_0=credential.helper", "GIT_CONFIG_VALUE_0=x", "GIT_CONFIG_GLOBAL=/x",
		"CLOUDSDK_COMPUTE_ZONE=z", "FLOX_ENV=/f", "HOME=/home/agent-main",
	})
	want := []string{"CLOUDSDK_COMPUTE_ZONE=z", "FLOX_ENV=/f", "HOME=/home/agent-main", "PATH=" + AgentBinDir + ":/flox/bin:/usr/bin"}
	if strings.Join(env, " ") != strings.Join(want, " ") {
		t.Errorf("got  %v\nwant %v", env, want)
	}
}

func TestAgentEnvExecs(t *testing.T) {
	f := newFakeBox(t, agentMain)
	f.Environ = []string{"PATH=/usr/bin", "KUBECONFIG=/x"}
	if code := f.main("devbox-agent-env", "claude", "-p", "hi"); code != 0 {
		t.Fatal(code)
	}
	if strings.Join(f.execArgv, " ") != "claude -p hi" || contains(f.execEnv, "KUBECONFIG=/x") {
		t.Errorf("argv %v env %v", f.execArgv, f.execEnv)
	}
	if code := newFakeBox(t, agentMain).main("devbox-agent-env"); code != 2 {
		t.Errorf("no command: exit %d", code)
	}
}

func TestAgentList(t *testing.T) {
	f := newFakeBox(t, dev).withConfig(sampleConfig(t))
	f.main("devbox-agent", "--list")
	out := f.out.String()
	if !strings.Contains(out, "the default is main") || !strings.Contains(out, "main         agent-main           example/app") {
		t.Errorf("out:\n%s", out)
	}
}

func TestAgentShell(t *testing.T) {
	f := newFakeBox(t, dev).withConfig(sampleConfig(t))
	f.file("/home/dev/.zshrc", "prompt", 0o644)
	if code := f.main("devbox-agent", "--as", "docs"); code != 0 {
		t.Fatalf("exit %d: %s", code, f.err.String())
	}
	argv := strings.Join(f.execArgv, " ")
	if !strings.HasPrefix(argv, "sudo -u agent-docs -- env -i HOME=/home/agent-docs USER=agent-docs") ||
		!strings.HasSuffix(argv, `bash -lc cd ~ && exec "$@" devbox-agent /usr/bin/zsh -l`) {
		t.Errorf("argv %s", argv)
	}
	if f.chdir != "/" {
		t.Errorf("chdir %q", f.chdir)
	}
	// The shell files went across through tar.
	if !f.ran("tar -C /home/dev -cf - -- .zshrc") ||
		!f.ran("sudo -u agent-docs -- tar -C /home/agent-docs -xf - --no-same-owner --no-same-permissions") {
		t.Errorf("runs %v", f.runs)
	}
}

func TestAgentUnknownIdentity(t *testing.T) {
	f := newFakeBox(t, dev).withConfig(sampleConfig(t))
	if code := f.main("devbox-agent", "--as=nobody", "true"); code != 2 || f.execArgv != nil {
		t.Errorf("exit %d argv %v", code, f.execArgv)
	}
}

// devCheckouts fakes dev's checkouts: ~/code/app (origin example/app), whose
// Flox environment includes ../common (a checkout of example/planning) and
// ../missing (nothing), and common includes ../shared, which isn't checked
// out but the config doesn't name either.
func devCheckouts(f *fakeBox) {
	f.answer("git -C /home/dev/code/app rev-parse --show-toplevel", "/home/dev/code/app\n", nil)
	f.answer("git -C /home/dev/code/app remote get-url origin", "git@github.com:Example/App.git\n", nil)
	f.answer("git -C /home/dev/code/common rev-parse --show-toplevel", "/home/dev/code/common\n", nil)
	f.answer("git -C /home/dev/code/common remote get-url origin", "git@github.com:example/planning.git\n", nil)
	for _, p := range []string{"/home/dev/code/missing", "/home/dev/code/shared"} {
		f.answer("git -C "+p+" rev-parse --show-toplevel", "", errExit1)
	}
	f.file("/home/dev/code/app/.flox/env/manifest.toml", `
version = 1
[include]
environments = [
  { dir = "../common" },  # the shared tools
  { dir = "../missing" },
  { remote = "someone/env" },
]
`, 0o644)
	f.file("/home/dev/code/common/.flox/env/manifest.toml", "version = 1\n[include]\nenvironments = [{ dir = \"../shared\" }]\n", 0o644)
}

func TestAgentCheckout(t *testing.T) {
	f := newFakeBox(t, dev).withConfig(sampleConfig(t))
	devCheckouts(f)
	if code := f.main("devbox-agent", "-C", "/home/dev/code/app"); code != 0 {
		t.Fatalf("exit %d: %s", code, f.err.String())
	}
	argv := strings.Join(f.execArgv, " ")
	want := `devbox-agent devbox-agent-workspace code/app git@github.com:Example/App.git code/common git@github.com:example/planning.git -- claude`
	if !strings.HasPrefix(argv, "sudo -u agent-main ") || !strings.HasSuffix(argv, want) {
		t.Errorf("argv %s\nwant suffix %s", argv, want)
	}
	for _, msg := range []string{"running as agent-main (identity main)", "won't get /home/dev/code/missing", "won't get /home/dev/code/shared"} {
		if !strings.Contains(f.err.String(), msg) {
			t.Errorf("stderr lacks %q:\n%s", msg, f.err.String())
		}
	}
}

func TestAgentCheckoutRegistryInclude(t *testing.T) {
	// An include dev has no checkout of, but the config's checkouts name.
	cfg := sampleConfig(t)
	cfg.Checkouts["example/shared"] = "code/missing"
	f := newFakeBox(t, dev).withConfig(cfg)
	devCheckouts(f)
	f.main("devbox-agent", "-C", "/home/dev/code/app", "true")
	if argv := strings.Join(f.execArgv, " "); !strings.Contains(argv, "code/missing https://github.com/example/shared.git -- true") {
		t.Errorf("argv %s", argv)
	}
}

func TestAgentCheckoutNoIdentity(t *testing.T) {
	f := newFakeBox(t, dev).withConfig(sampleConfig(t))
	f.answer("git -C /home/dev/code/x rev-parse --show-toplevel", "/home/dev/code/x\n", nil)
	f.answer("git -C /home/dev/code/x remote get-url origin", "https://github.com/someone/else\n", nil)
	if code := f.main("devbox-agent", "-C", "/home/dev/code/x"); code != 2 || f.execArgv != nil {
		t.Errorf("exit %d argv %v", code, f.execArgv)
	}
	if !strings.Contains(f.err.String(), "someone/else isn't any agent identity's default repo") {
		t.Errorf("stderr %s", f.err.String())
	}
	// Outside dev's home.
	f = newFakeBox(t, dev).withConfig(sampleConfig(t))
	f.answer("git -C /tmp/x rev-parse --show-toplevel", "/tmp/x\n", nil)
	if code := f.main("devbox-agent", "-C", "/tmp/x"); code != 1 || !strings.Contains(f.err.String(), "isn't under /home/dev") {
		t.Errorf("exit %d: %s", code, f.err.String())
	}
}

func TestAgentWorkspace(t *testing.T) {
	f := newFakeBox(t, agentMain).withConfig(sampleConfig(t))
	f.file("/home/agent-main/code/app/.git/HEAD", "ref", 0o644)
	f.file("/home/agent-main/code/app/.flox/env/manifest.toml", "[vars]\nGH_TOKEN = \"nope\"\n# KUBECONFIG in a comment\n", 0o644)
	code := f.main("devbox-agent-workspace", "code/app", "https://github.com/example/app.git",
		"code/common", "https://github.com/example/planning.git", "--", "claude", "--resume")
	if code != 0 {
		t.Fatalf("exit %d: %s", code, f.err.String())
	}
	if !f.ran("git -C /home/agent-main/code/app fetch --prune --quiet") ||
		!f.ran("git clone --quiet https://github.com/example/planning.git /home/agent-main/code/common") ||
		!f.ran("git config --global core.hooksPath /home/agent-main/.config/git/hooks") {
		t.Errorf("runs %v", f.runs)
	}
	if hook := f.read("/home/agent-main/.config/git/hooks/pre-push"); !strings.Contains(hook, `exec "$d" pre-push "$@"`) {
		t.Errorf("hook:\n%s", hook)
	}
	if strings.Join(f.execArgv, " ") != "flox activate -- devbox-agent-env claude --resume" || f.chdir != "/home/agent-main/code/app" {
		t.Errorf("argv %v chdir %s", f.execArgv, f.chdir)
	}
	if !strings.Contains(f.err.String(), "2:GH_TOKEN = \"nope\"") || strings.Contains(f.err.String(), "3:") {
		t.Errorf("stderr %s", f.err.String())
	}
}

func TestAgentWorkspaceRefuses(t *testing.T) {
	if code := newFakeBox(t, dev).main("devbox-agent-workspace", "code/app", "u", "--", "true"); code != 2 {
		t.Errorf("dev: exit %d", code)
	}
	f := newFakeBox(t, agentMain)
	if code := f.main("devbox-agent-workspace", "../../etc", "u", "--", "true"); code != 1 || !strings.Contains(f.err.String(), "refusing path") {
		t.Errorf("escape: exit %d: %s", code, f.err.String())
	}
	if _, err := os.Stat(f.Path("/etc")); err == nil {
		t.Error("created a directory outside the home")
	}
}

func TestSafeRel(t *testing.T) {
	for rel, want := range map[string]bool{"code/app": true, "a": true, "": false, "/etc": false, "../x": false, "code/./x": false, "code//x": false} {
		if safeRel(rel) != want {
			t.Errorf("safeRel(%q) != %v", rel, want)
		}
	}
}

func TestRepo(t *testing.T) {
	f := newFakeBox(t, dev).withConfig(sampleConfig(t))
	f.answer("ssh-add -l", "", errExit1)
	// Cloning app creates its manifest, which includes ../common.
	f.file("/home/dev/code/app/.flox/env/manifest.toml", "[include]\nenvironments = [{ dir = \"../common\" }]\n", 0o644)
	if code := f.main("devbox-repo", "Example/App.git"); code != 0 {
		t.Fatalf("exit %d: %s", code, f.err.String())
	}
	for _, want := range []string{
		"git clone -q https://github.com/example/app.git /home/dev/code/app",
		"git clone -q https://github.com/example/planning.git /home/dev/code/common",
		"flox -q activate -d /home/dev/code/app -- true",
		"devbox-agent -C /home/dev/code/app true",
	} {
		if !f.ran(want) {
			t.Errorf("didn't run %q; runs %v", want, f.runs)
		}
	}
	if env := f.runEnvs["git clone -q https://github.com/example/app.git /home/dev/code/app"]; !contains(env, "GIT_TERMINAL_PROMPT=0") {
		t.Errorf("HTTPS clone env %v", env)
	}
	if !strings.Contains(f.out.String(), "identity main has its clone") {
		t.Errorf("out %s", f.out.String())
	}

	// Over SSH with a forwarded agent; a repo with no identity gets only
	// dev's clone.
	f = newFakeBox(t, dev).withConfig(sampleConfig(t))
	if code := f.main("devbox-repo", "example/planning"); code != 0 {
		t.Fatalf("exit %d: %s", code, f.err.String())
	}
	if !f.ran("git clone -q git@github.com:example/planning.git /home/dev/code/common") || f.ran("devbox-agent -C /home/dev/code/common true") {
		t.Errorf("runs %v", f.runs)
	}
}

func TestRepoRefuses(t *testing.T) {
	f := newFakeBox(t, dev).withConfig(sampleConfig(t))
	if code := f.main("devbox-repo", "example/unmapped"); code != 1 || !strings.Contains(f.err.String(), "isn't mapped") {
		t.Errorf("exit %d: %s", code, f.err.String())
	}
	if code := newFakeBox(t, agentMain).withConfig(sampleConfig(t)).main("devbox-repo", "example/app"); code != 1 {
		t.Errorf("agent: exit %d", code)
	}
	if code := newFakeBox(t, dev).main("devbox-repo", "not a repo"); code != 2 {
		t.Errorf("bad arg: exit %d", code)
	}
}
