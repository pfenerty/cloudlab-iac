package box

import (
	"bufio"
	"context"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// gitHooks are the hooks devbox-agent-workspace stubs globally for agents.
var gitHooks = []string{"pre-commit", "prepare-commit-msg", "post-commit", "post-checkout", "post-merge", "post-rewrite", "pre-push"}

// hookStub hands a hook to common's dispatcher (bd-sync, then the repo's own
// .beads/hooks/<hook>), or to the repo's hook alone without common.
const hookStub = `#!/bin/sh
# Written by devbox-agent-workspace; see ~/code/common/bin/git-hook-dispatch.
d="$HOME/code/common/bin/git-hook-dispatch"
[ -x "$d" ] && exec "$d" %[1]s "$@"
r=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
[ -x "$r/.beads/hooks/%[1]s" ] && exec "$r/.beads/hooks/%[1]s" "$@"
exit 0
`

// credentialVarMention finds a credential variable named in a manifest line.
var credentialVarMention = regexp.MustCompile(`(^|[^A-Za-z0-9_])(KUBECONFIG|GOOGLE_APPLICATION_CREDENTIALS|CLOUDSDK_AUTH_[A-Z_]+|CLOUDSDK_CORE_(PROJECT|ACCOUNT)|CLOUDSDK_CONFIG|CLOUDSDK_ACTIVE_CONFIG_NAME|GH_TOKEN|GITHUB_TOKEN|GIT_CONFIG_[A-Z_]+|GIT_ASKPASS)([^A-Za-z0-9_]|$)`)

// AgentWorkspace is devbox-agent-workspace REL URL [INC_REL INC_URL]... --
// CMD...: the agent user's half of `devbox-agent -C`. It makes sure the
// agent has its own clone of URL at ~/REL, and of each include at ~/INC_REL,
// then runs CMD in ~/REL, inside its Flox environment if it has one. New
// clones come through the GitHub App; existing ones are only fetched, so the
// agent's branches and uncommitted work stay put.
func AgentWorkspace(ctx context.Context, b *Box, args []string) error {
	if !b.User.IsAgent() {
		return UsageError("devbox-agent-workspace: for agent users alone; use devbox-agent -C")
	}
	if err := b.writeHookStubs(ctx); err != nil {
		return err
	}
	if len(args) < 2 {
		return UsageError("usage: devbox-agent-workspace REL URL [INC_REL INC_URL]... -- CMD...")
	}
	rel, url := args[0], args[1]
	args = args[2:]

	// Includes first, so the repo's hooks and Flox environment find them. A
	// missing include warns: flox will say what it lacks.
	var includeDirs []string
	for len(args) > 0 && args[0] != "--" {
		if len(args) < 2 {
			return UsageError(fmt.Sprintf("devbox-agent: include %s has no URL", args[0]))
		}
		includeDirs = append(includeDirs, filepath.Join(b.User.Home, args[0]))
		if err := b.cloneOrFetch(ctx, args[0], args[1]); err != nil {
			b.Errf("devbox-agent: no ~/%s (is the GitHub App installed on %s?)", args[0], args[1])
		}
		args = args[2:]
	}
	if len(args) > 0 && args[0] == "--" {
		args = args[1:]
	}
	if len(args) == 0 {
		args = []string{"claude"}
	}
	if err := b.cloneOrFetch(ctx, rel, url); err != nil {
		return err
	}
	dir := filepath.Join(b.User.Home, rel)
	if err := b.Chdir(dir); err != nil {
		return err
	}

	// A Flox environment that sets credential variables is overridden (see
	// devbox-agent-env), but say so: the repo expects something the agent
	// won't get.
	for _, d := range append([]string{dir}, includeDirs...) {
		if hits := credentialLines(b.Path(floxManifest(d))); len(hits) > 0 {
			b.Errf("devbox-agent: %s sets credential variables; the agent's own replace them:\n%s", floxManifest(d), strings.Join(hits, "\n"))
		}
	}
	if _, err := os.Stat(b.Path(floxManifest(dir))); err == nil {
		return b.Exec(append([]string{"flox", "activate", "--", "devbox-agent-env"}, args...), b.Environ)
	}
	return b.Exec(append([]string{"devbox-agent-env"}, args...), b.Environ)
}

// writeHookStubs writes the global hook stubs and points core.hooksPath at
// them. Never a repo-local core.hooksPath, which would skip them.
func (b *Box) writeHookStubs(ctx context.Context) error {
	hooks := filepath.Join(b.User.Home, ".config", "git", "hooks")
	if err := os.MkdirAll(b.Path(hooks), 0o755); err != nil {
		return err
	}
	for _, h := range gitHooks {
		if err := writeFileAtomic(b.Path(filepath.Join(hooks, h)), []byte(fmt.Sprintf(hookStub, h)), 0o755); err != nil {
			return err
		}
	}
	return b.Run(ctx, Cmd{Name: "git", Args: []string{"config", "--global", "core.hooksPath", hooks}})
}

// safeRel reports whether rel is a path under a home: relative, with no . or
// .. parts.
func safeRel(rel string) bool {
	if rel == "" || strings.HasPrefix(rel, "/") {
		return false
	}
	for _, p := range strings.Split(rel, "/") {
		if p == "" || p == "." || p == ".." {
			return false
		}
	}
	return true
}

func (b *Box) cloneOrFetch(ctx context.Context, rel, url string) error {
	if !safeRel(rel) {
		return fmt.Errorf("devbox-agent: refusing path %s", rel)
	}
	dest := filepath.Join(b.User.Home, rel)
	if fi, err := os.Stat(b.Path(filepath.Join(dest, ".git"))); err == nil && fi.IsDir() {
		if err := b.Run(ctx, Cmd{Name: "git", Args: []string{"-C", dest, "fetch", "--prune", "--quiet"}}); err != nil {
			b.Errf("devbox-agent: couldn't fetch ~/%s; using it as it is", rel)
		}
		return nil
	}
	b.Errf("devbox-agent: cloning %s into ~/%s", url, rel)
	if err := os.MkdirAll(b.Path(filepath.Dir(dest)), 0o755); err != nil {
		return err
	}
	return b.Run(ctx, Cmd{Name: "git", Args: []string{"clone", "--quiet", url, dest}})
}

// credentialLines is the lines of a manifest, with their numbers, that name a
// credential variable outside a comment.
func credentialLines(manifest string) []string {
	f, err := os.Open(manifest)
	if err != nil {
		return nil
	}
	defer f.Close()
	var hits []string
	sc := bufio.NewScanner(f)
	n := 0
	for sc.Scan() {
		n++
		line := sc.Text()
		if strings.HasPrefix(strings.TrimSpace(line), "#") {
			continue
		}
		if credentialVarMention.MatchString(line) {
			hits = append(hits, fmt.Sprintf("%d:%s", n, line))
		}
	}
	return hits
}
