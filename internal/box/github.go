package box

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// tokenCacheFor is how long a cached installation token is reused (they
// last an hour).
const tokenCacheFor = 50 * time.Minute

var ownerRe = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,38}$`)

// agentIdentity is the identity of an agent user (agent-<identity>).
func agentIdentity(u User) string { return strings.TrimPrefix(u.Name, "agent-") }

// GitHubToken is devbox-github-token [OWNER[/REPO]]: a GitHub installation
// token for OWNER (default: the config's default owner), from Octo STS, as
// this agent user's identity. Given a REPO it asks for the policy that
// covers it (<identity> for repos the identity may change, <identity>-read
// for those it may only read); otherwise <identity>. Tokens are cached in
// the user's /run/user for 50 minutes.
func GitHubToken(ctx context.Context, b *Box, args []string) error {
	if len(args) > 1 {
		return UsageError("usage: devbox-github-token [OWNER[/REPO]]")
	}
	target := ""
	if len(args) == 1 {
		target = args[0]
	}
	tok, err := githubToken(ctx, b, target)
	if err != nil {
		return err
	}
	fmt.Fprintln(b.Stdout, tok)
	return nil
}

func githubToken(ctx context.Context, b *Box, target string) (string, error) {
	cfg, err := b.Config()
	if err != nil {
		return "", err
	}
	if cfg.GitHub == nil {
		return "", errors.New("this workspace gives agents no GitHub access (agent_github)")
	}
	if target == "" {
		target = cfg.GitHub.DefaultOwner
	}
	target = strings.TrimSuffix(strings.ToLower(target), ".git")
	owner, _, hasRepo := strings.Cut(target, "/")
	if !ownerRe.MatchString(owner) {
		return "", fmt.Errorf("bad owner %s", owner)
	}
	identity := agentIdentity(b.User)
	agent, ok := cfg.Agents[identity]
	if !ok || agent.User != b.User.Name {
		return "", fmt.Errorf("%s isn't an agent identity's user", b.User.Name)
	}
	policy := identity
	if hasRepo {
		if p, ok := agent.GitHubPolicies[target]; ok {
			policy = p
		}
	}

	cache := b.Path(fmt.Sprintf("/run/user/%d/github-token-%s-%s", b.User.UID, owner, policy))
	if fi, err := os.Stat(cache); err == nil && fi.Size() > 0 && b.Now().Sub(fi.ModTime()) < tokenCacheFor {
		if data, err := os.ReadFile(cache); err == nil {
			return strings.TrimSpace(string(data)), nil
		}
	}

	jwtPath := b.Path(filepath.Join(agent.RunDir, "github", "jwt_svid"))
	jwt, err := os.ReadFile(jwtPath)
	if err != nil {
		return "", fmt.Errorf("no Octo STS JWT for %s at %s (is devbox-agent-%s-tbot running?)", identity, filepath.Join(agent.RunDir, "github", "jwt_svid"), identity)
	}
	u := strings.TrimSuffix(cfg.GitHub.STSURL, "/") + "/sts/exchange?" + url.Values{"scope": {owner}, "identity": {policy}}.Encode()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(jwt)))
	resp, err := b.HTTP.Do(req)
	if err != nil {
		return "", fmt.Errorf("Octo STS unreachable: %w", err)
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return "", fmt.Errorf("Octo STS: %w", err)
	}
	var out struct {
		Token   string `json:"token"`
		Message string `json:"message"`
	}
	if json.Unmarshal(body, &out) != nil || out.Token == "" || resp.StatusCode != http.StatusOK {
		msg := out.Message
		if msg == "" {
			msg = strings.TrimSpace(string(body))
		}
		return "", fmt.Errorf("Octo STS refused %s (%s) for %s: %s", identity, policy, owner, msg)
	}
	if err := os.MkdirAll(filepath.Dir(cache), 0o700); err == nil {
		_ = writeFileAtomic(cache, []byte(out.Token+"\n"), 0o600)
	}
	return out.Token, nil
}

// GitCredential is git-credential-devbox-github get: an installation token
// for github.com/OWNER/REPO, for agent users only. It's in /etc/gitconfig,
// so everyone's git asks it; anyone else gets nothing, and git goes on to
// their own helpers.
func GitCredential(ctx context.Context, b *Box, args []string) error {
	if len(args) == 0 || args[0] != "get" || !b.User.IsAgent() {
		return nil
	}
	host, path := "", ""
	sc := bufio.NewScanner(b.Stdin)
	for sc.Scan() {
		line := sc.Text()
		if line == "" {
			break
		}
		k, v, _ := strings.Cut(line, "=")
		switch k {
		case "host":
			host = v
		case "path":
			path = v
		}
	}
	if host != "github.com" {
		return nil
	}
	parts := strings.SplitN(path, "/", 3)
	repo := ""
	if len(parts) >= 2 {
		repo = parts[0] + "/" + parts[1]
	} else if len(parts) == 1 {
		repo = parts[0]
	}
	tok, err := githubToken(ctx, b, repo)
	if err != nil {
		// git falls through to the next helper, or fails the operation.
		b.Errf("devbox-github-token: %v", err)
		return nil
	}
	fmt.Fprintf(b.Stdout, "username=x-access-token\npassword=%s\n", tok)
	return nil
}

var originRe = regexp.MustCompile(`^.*github\.com[:/]([^/]+/[^/]+)$`)

// githubRepo is OWNER/REPO for a GitHub remote URL, or "".
func githubRepo(remote string) string {
	m := originRe.FindStringSubmatch(strings.TrimSpace(remote))
	if m == nil {
		return ""
	}
	return strings.TrimSuffix(m[1], ".git")
}

// GH is the agents' gh: gh with a token for this checkout's GitHub repo (else
// the default owner). With a reviewer configured, agents' PRs merge only with
// that person's approval: `gh pr create` requests it unless a reviewer is
// named, and `gh pr merge` is refused here (GitHub would refuse it too).
func GH(ctx context.Context, b *Box, args []string) error {
	cfg, err := b.Config()
	if err != nil {
		return err
	}
	if cfg.GitHub != nil && cfg.GitHub.Reviewer != nil && *cfg.GitHub.Reviewer != "" {
		reviewer := *cfg.GitHub.Reviewer
		if len(args) >= 2 && args[0] == "pr" {
			switch args[1] {
			case "merge":
				return fmt.Errorf("agents don't merge. %s reviews and merges this PR", reviewer)
			case "create":
				if !namesReviewer(args) {
					args = append(args, "--reviewer", reviewer)
				}
			}
		}
	}
	repo := ""
	if out, err := b.Output(ctx, Cmd{Name: "git", Args: []string{"remote", "get-url", "origin"}, Stderr: io.Discard}); err == nil {
		repo = githubRepo(string(out))
	}
	tok, err := githubToken(ctx, b, repo)
	if err != nil {
		return err
	}
	real := b.realGH()
	env := withEnv(b.Environ, "GH_TOKEN", tok)
	return b.Exec(append([]string{real}, args...), env)
}

func namesReviewer(args []string) bool {
	for _, a := range args {
		if a == "-r" || a == "--reviewer" || strings.HasPrefix(a, "--reviewer=") || (strings.HasPrefix(a, "-r") && len(a) > 2) {
			return true
		}
	}
	return false
}

// realGH is the first gh on PATH that isn't this wrapper (a Flox
// environment's pinned gh, say), else the system's: /usr/bin/gh, or the
// NixOS image's.
func (b *Box) realGH() string {
	self, _ := os.Executable()
	selfDir := ""
	if self != "" {
		if r, err := filepath.EvalSymlinks(self); err == nil {
			selfDir = filepath.Dir(r)
		}
	}
	for _, dir := range filepath.SplitList(b.Getenv("PATH")) {
		if dir == "" || dir == AgentBinDir {
			continue
		}
		if r, err := filepath.EvalSymlinks(b.Path(dir)); err == nil && r == selfDir {
			continue
		}
		p := filepath.Join(dir, "gh")
		fi, err := os.Stat(b.Path(p))
		if err != nil || !fi.Mode().IsRegular() || fi.Mode()&0o111 == 0 {
			continue
		}
		// A gh that is this same binary (linked under another name).
		if r, err := filepath.EvalSymlinks(b.Path(p)); err == nil && self != "" && r == mustEval(self) {
			continue
		}
		return p
	}
	if b.nixOS() {
		return systemBin + "gh"
	}
	return "/usr/bin/gh"
}

func mustEval(p string) string {
	r, err := filepath.EvalSymlinks(p)
	if err != nil {
		return p
	}
	return r
}

// withEnv returns env with k set to v (replacing any earlier value).
func withEnv(env []string, k, v string) []string {
	out := make([]string, 0, len(env)+1)
	for _, kv := range env {
		if !strings.HasPrefix(kv, k+"=") {
			out = append(out, kv)
		}
	}
	return append(out, k+"="+v)
}
