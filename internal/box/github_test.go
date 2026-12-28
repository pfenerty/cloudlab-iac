package box

import (
	"net/http"
	"os"
	"strings"
	"testing"
)

func agentBox(t *testing.T) *fakeBox {
	f := newFakeBox(t, agentMain).withConfig(sampleConfig(t))
	f.file("/run/devbox-agent-main/github/jwt_svid", "the-jwt\n", 0o600)
	return f
}

func TestGitHubTokenExchangesAndCaches(t *testing.T) {
	s := newSTS(t, http.StatusOK, `{"token":"ghs_one"}`)
	f := agentBox(t).withSTS(s)
	for range 2 {
		f.out.Reset()
		if code := f.main("devbox-github-token", "Example/App.git"); code != 0 {
			t.Fatalf("exit %d: %s", code, f.err.String())
		}
		if f.out.String() != "ghs_one\n" {
			t.Errorf("out %q", f.out.String())
		}
	}
	if s.hits != 1 {
		t.Errorf("Octo STS hit %d times, want 1 (cached)", s.hits)
	}
	if s.query[0] != "identity=main&scope=example" || s.auth[0] != "Bearer the-jwt" {
		t.Errorf("query %q auth %q", s.query[0], s.auth[0])
	}
	cache := f.Path("/run/user/2001/github-token-example-main")
	if fi, err := os.Stat(cache); err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("cache: %v %v", fi, err)
	}
}

func TestGitHubTokenPolicies(t *testing.T) {
	s := newSTS(t, http.StatusOK, `{"token":"ghs"}`)
	f := agentBox(t).withSTS(s)
	for _, target := range []string{"example/planning", "example/other", ""} {
		f.main("devbox-github-token", target)
	}
	want := []string{"identity=main-read&scope=example", "identity=main&scope=example", "identity=main&scope=example"}
	// The second and third share the cache of the first <identity> token.
	if s.hits != 2 || s.query[0] != want[0] || s.query[1] != want[1] {
		t.Errorf("hits %d, queries %v", s.hits, s.query)
	}
}

func TestGitHubTokenStaleCache(t *testing.T) {
	s := newSTS(t, http.StatusOK, `{"token":"fresh"}`)
	f := agentBox(t).withSTS(s)
	f.file("/run/user/2001/github-token-example-main", "stale\n", 0o600)
	old := f.Now().Add(-51 * 60e9)
	os.Chtimes(f.Path("/run/user/2001/github-token-example-main"), old, old)
	f.main("devbox-github-token")
	if f.out.String() != "fresh\n" || s.hits != 1 {
		t.Errorf("out %q, hits %d", f.out.String(), s.hits)
	}
}

func TestGitHubTokenErrors(t *testing.T) {
	s := newSTS(t, http.StatusForbidden, `{"message":"no policy"}`)
	f := agentBox(t).withSTS(s)
	if code := f.main("devbox-github-token", "example"); code != 1 || !strings.Contains(f.err.String(), "Octo STS refused main (main) for example: no policy") {
		t.Errorf("exit %d: %s", code, f.err.String())
	}
	f = agentBox(t).withSTS(s)
	if code := f.main("devbox-github-token", "bad_owner!"); code != 1 || !strings.Contains(f.err.String(), "bad owner") {
		t.Errorf("exit %d: %s", code, f.err.String())
	}
	f = newFakeBox(t, agentMain).withConfig(sampleConfig(t)).withSTS(s)
	if code := f.main("devbox-github-token"); code != 1 || !strings.Contains(f.err.String(), "devbox-agent-main-tbot running") {
		t.Errorf("no JWT: exit %d: %s", code, f.err.String())
	}
	f = newFakeBox(t, dev).withConfig(sampleConfig(t))
	if code := f.main("devbox-github-token"); code != 1 || !strings.Contains(f.err.String(), "isn't an agent identity's user") {
		t.Errorf("dev: exit %d: %s", code, f.err.String())
	}
}

func TestGitCredential(t *testing.T) {
	s := newSTS(t, http.StatusOK, `{"token":"ghs_cred"}`)
	f := agentBox(t).withSTS(s)
	f.Stdin = strings.NewReader("protocol=https\nhost=github.com\npath=example/app.git\n\n")
	if code := f.main("git-credential-devbox-github", "get"); code != 0 {
		t.Fatalf("exit %d", code)
	}
	if f.out.String() != "username=x-access-token\npassword=ghs_cred\n" {
		t.Errorf("out %q", f.out.String())
	}

	// Other hosts, other operations and non-agents get nothing.
	for _, tc := range []struct {
		u     User
		op    string
		stdin string
	}{
		{agentMain, "get", "protocol=https\nhost=gitlab.com\n\n"},
		{agentMain, "store", "protocol=https\nhost=github.com\n\n"},
		{dev, "get", "protocol=https\nhost=github.com\npath=example/app\n\n"},
	} {
		f := newFakeBox(t, tc.u).withConfig(sampleConfig(t)).withSTS(s)
		f.Stdin = strings.NewReader(tc.stdin)
		if code := f.main("git-credential-devbox-github", tc.op); code != 0 || f.out.Len() != 0 {
			t.Errorf("%s %s: exit %d, out %q", tc.u.Name, tc.op, code, f.out.String())
		}
	}
}

func TestGHWrapper(t *testing.T) {
	s := newSTS(t, http.StatusOK, `{"token":"ghs_gh"}`)
	f := agentBox(t).withSTS(s)
	f.answer("git remote get-url origin", "git@github.com:example/app.git\n", nil)
	f.file("/usr/bin/gh", "#!/bin/sh\n", 0o755)
	if code := f.main("gh", "pr", "create", "--fill"); code != 0 {
		t.Fatalf("exit %d: %s", code, f.err.String())
	}
	if got := strings.Join(f.execArgv, " "); got != "/usr/bin/gh pr create --fill --reviewer example-reviewer" {
		t.Errorf("argv %q", got)
	}
	if !contains(f.execEnv, "GH_TOKEN=ghs_gh") {
		t.Errorf("env lacks GH_TOKEN: %v", f.execEnv)
	}

	f = agentBox(t).withSTS(s)
	f.main("gh", "pr", "create", "-r", "someone")
	if strings.Contains(strings.Join(f.execArgv, " "), "example-reviewer") {
		t.Errorf("added a reviewer to one that names one: %v", f.execArgv)
	}

	f = agentBox(t).withSTS(s)
	if code := f.main("gh", "pr", "merge", "1"); code != 1 || f.execArgv != nil || !strings.Contains(f.err.String(), "agents don't merge") {
		t.Errorf("merge: exit %d, argv %v, err %s", code, f.execArgv, f.err.String())
	}
}

func TestGithubRepo(t *testing.T) {
	for in, want := range map[string]string{
		"git@github.com:Example/App.git":     "Example/App",
		"https://github.com/example/app":     "example/app",
		"ssh://git@github.com/example/app\n": "example/app",
		"https://gitlab.com/example/app":     "",
		"/srv/git/app":                       "",
	} {
		if got := githubRepo(in); got != want {
			t.Errorf("githubRepo(%q) = %q, want %q", in, got, want)
		}
	}
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}

func TestRealGHFallsBackToTheSystems(t *testing.T) {
	f := newFakeBox(t, agentMain)
	f.Environ = []string{"PATH=" + AgentBinDir + ":/bin"}
	if got := f.realGH(); got != "/usr/bin/gh" {
		t.Errorf("Ubuntu: %s", got)
	}
	f.file("/etc/NIXOS", "", 0o644)
	if got := f.realGH(); got != systemBin+"gh" {
		t.Errorf("NixOS: %s", got)
	}
}
