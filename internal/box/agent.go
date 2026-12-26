package box

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/pfenerty/cloudlab-iac/internal/config"
)

// agentPath is the PATH an agent's fresh login starts from; its login shell's
// profile adds the rest.
const agentPath = "/usr/local/bin:/usr/bin:/bin:/run/current-system/sw/bin"

// Agent is devbox-agent: run things as an agent user, never as you.
//
//	devbox-agent [--as NAME]                   a login shell as an agent user, in its home
//	devbox-agent [--as NAME] CMD...            CMD as an agent user, in its home
//	devbox-agent [--as NAME] -C DIR [CMD...]   CMD (default: claude) in the agent user's own
//	                                           clone of your checkout DIR, in its Flox environment
//	devbox-agent --list                        the identities, and the repos each is the default for
//
// --as picks the identity. Otherwise -C runs as the identity whose default
// repos include the checkout's origin, and refuses a repo that's no
// identity's; without -C, it runs as the default identity.
//
// -C mirrors your checkout into the agent user's home at the same path,
// cloned from the same remote through the GitHub App, and the checkouts its
// Flox environment includes by path (such as ../common), so the include
// resolves the same way. An include you have no checkout of is cloned from
// the repository the config's checkouts name for its path. Only your
// checkouts' paths and remotes cross over, never their files: the agent could
// otherwise plant hooks that later run as you.
//
// The agent starts from a fresh environment: nothing of yours carries over
// but the terminal settings.
func Agent(ctx context.Context, b *Box, args []string) error {
	cfg, err := b.Config()
	if err != nil {
		return err
	}
	identity := ""
	if len(args) > 0 {
		switch a := args[0]; {
		case a == "--list":
			fmt.Fprintf(b.Stdout, "Agent identities (name, user, default repos; the default is %s):\n", cfg.AgentDefault)
			listIdentities(b.Stdout, cfg)
			return nil
		case a == "--as":
			if len(args) < 2 {
				return UsageError("usage: devbox-agent --as NAME ...")
			}
			identity, args = args[1], args[2:]
		case strings.HasPrefix(a, "--as="):
			identity, args = strings.TrimPrefix(a, "--as="), args[1:]
		}
	}

	if len(args) == 0 || args[0] != "-C" {
		if identity == "" {
			identity = cfg.AgentDefault
		}
		agent, err := pickIdentity(b, cfg, identity)
		if err != nil {
			return err
		}
		b.syncShellFiles(ctx, cfg, agent)
		if len(args) == 0 {
			args = []string{cfg.AgentShell, "-l"}
		}
		return b.runAsAgent(agent, args)
	}

	if len(args) < 2 {
		return UsageError("usage: devbox-agent -C DIR [CMD...]")
	}
	dir, cmd := args[1], args[2:]
	if len(cmd) == 0 {
		cmd = []string{"claude"}
	}
	main, err := b.checkout(ctx, dir)
	if err != nil {
		return err
	}
	if identity == "" {
		repo := strings.ToLower(githubRepo(main.url))
		identity = identityForRepo(cfg, repo)
		if identity == "" {
			if repo == "" {
				repo = main.url
			}
			b.Errf("devbox-agent: %s isn't any agent identity's default repo. Pick one with --as NAME:", repo)
			listIdentities(b.Stderr, cfg)
			return ExitError(2)
		}
	}
	agent, err := pickIdentity(b, cfg, identity)
	if err != nil {
		return err
	}
	b.Errf("devbox-agent: running as %s (identity %s)", agent.User, identity)
	b.syncShellFiles(ctx, cfg, agent)

	includes := b.agentIncludes(ctx, cfg, main.top)
	argv := append([]string{"devbox-agent-workspace", main.rel, main.url}, includes...)
	argv = append(append(argv, "--"), cmd...)
	return b.runAsAgent(agent, argv)
}

func listIdentities(w io.Writer, cfg *config.Config) {
	for _, name := range cfg.AgentNames() {
		a := cfg.Agents[name]
		fmt.Fprintf(w, "  %-12s %-20s %s\n", name, a.User, strings.Join(a.Repos, " "))
	}
}

// identityForRepo is the identity whose default repos include repo
// (lowercase OWNER/REPO), or "".
func identityForRepo(cfg *config.Config, repo string) string {
	if repo == "" {
		return ""
	}
	for _, name := range cfg.AgentNames() {
		for _, r := range cfg.Agents[name].Repos {
			if strings.ToLower(r) == repo {
				return name
			}
		}
	}
	return ""
}

type agentUser struct {
	identity, User, Home string
}

func pickIdentity(b *Box, cfg *config.Config, identity string) (agentUser, error) {
	a, ok := cfg.Agents[identity]
	if !ok {
		b.Errf("devbox-agent: no agent identity %s. The identities:", identity)
		listIdentities(b.Stderr, cfg)
		return agentUser{}, ExitError(2)
	}
	home := a.Home
	if u, err := b.LookupUser(a.User); err == nil && u.Home != "" {
		home = u.Home
	}
	return agentUser{identity: identity, User: a.User, Home: home}, nil
}

// syncShellFiles copies your shell's look (the config's agent_shell_files:
// prompt, plugins, themes) from your home into the agent's, one way, at
// each launch. tar keeps symlinks as links, so nothing they point at comes
// along.
func (b *Box) syncShellFiles(ctx context.Context, cfg *config.Config, a agentUser) {
	var files []string
	for _, f := range cfg.AgentShellFiles {
		if _, err := os.Lstat(b.Path(filepath.Join(b.User.Home, f))); err == nil {
			files = append(files, f)
		}
	}
	if len(files) == 0 {
		return
	}
	var archive bytes.Buffer
	err := b.Run(ctx, Cmd{Name: "tar", Args: append([]string{"-C", b.User.Home, "-cf", "-", "--"}, files...), Stdout: &archive, Stderr: io.Discard})
	if err == nil {
		err = b.Run(ctx, Cmd{Name: "sudo", Args: []string{"-u", a.User, "--", "tar", "-C", a.Home, "-xf", "-", "--no-same-owner", "--no-same-permissions"}, Stdin: &archive})
	}
	if err != nil {
		b.Errf("devbox-agent: couldn't copy your shell's look into %s's home", a.User)
	}
}

// runAsAgent replaces this process with argv as the agent user, in its home,
// through a login shell with a fresh environment. Not `sudo -i`, which
// re-quotes the arguments and breaks any that hold newlines.
func (b *Box) runAsAgent(a agentUser, argv []string) error {
	keep := func(k, def string) string {
		if v := b.Getenv(k); v != "" {
			return v
		}
		return def
	}
	sudo := []string{"sudo", "-u", a.User, "--", "env", "-i",
		"HOME=" + a.Home, "USER=" + a.User, "LOGNAME=" + a.User, "SHELL=/bin/bash", "PATH=" + agentPath,
		"TERM=" + keep("TERM", "xterm-256color"), "COLORTERM=" + b.Getenv("COLORTERM"), "LANG=" + keep("LANG", "C.UTF-8"),
		"bash", "-lc", `cd ~ && exec "$@"`, "devbox-agent"}
	if err := b.Chdir("/"); err != nil {
		return err
	}
	return b.Exec(append(sudo, argv...), b.Environ)
}

type checkoutInfo struct {
	top, rel, url string
}

// checkout is your git checkout holding path: its top directory, that
// directory relative to your home, and its origin.
func (b *Box) checkout(ctx context.Context, path string) (checkoutInfo, error) {
	out, err := b.Output(ctx, Cmd{Name: "git", Args: []string{"-C", path, "rev-parse", "--show-toplevel"}, Stderr: io.Discard})
	if err != nil {
		return checkoutInfo{}, fmt.Errorf("%s isn't in a git checkout", path)
	}
	top := strings.TrimSpace(string(out))
	rel, ok := strings.CutPrefix(top, strings.TrimSuffix(b.User.Home, "/")+"/")
	if !ok {
		return checkoutInfo{}, fmt.Errorf("%s isn't under %s", top, b.User.Home)
	}
	out, err = b.Output(ctx, Cmd{Name: "git", Args: []string{"-C", top, "remote", "get-url", "origin"}, Stderr: io.Discard})
	if err != nil {
		return checkoutInfo{}, fmt.Errorf("%s has no origin remote", top)
	}
	return checkoutInfo{top: top, rel: rel, url: strings.TrimSpace(string(out))}, nil
}

// agentIncludes walks the Flox includes from top, and theirs in turn, and
// returns them as REL URL pairs for devbox-agent-workspace.
func (b *Box) agentIncludes(ctx context.Context, cfg *config.Config, top string) []string {
	var pairs []string
	seen := map[string]bool{top: true}
	pending := []string{top}
	home := strings.TrimSuffix(b.User.Home, "/") + "/"
	for len(pending) > 0 {
		t := pending[0]
		pending = pending[1:]
		incs, err := floxIncludes(b.Path(floxManifest(t)))
		if err != nil {
			b.Errf("devbox-agent: %s: %v", floxManifest(t), err)
			continue
		}
		for _, inc := range incs {
			p := resolvePath(t, inc)
			if seen[p] {
				continue
			}
			seen[p] = true
			if c, err := b.checkout(ctx, p); err == nil {
				pairs = append(pairs, c.rel, c.url)
				pending = append(pending, c.top)
				continue
			}
			if rel, ok := strings.CutPrefix(p, home); ok {
				if repo := repoAt(cfg, rel); repo != "" {
					// Not one of your checkouts, but the config knows the
					// repository that belongs there. Its own includes are
					// found once the agent has the clone.
					pairs = append(pairs, rel, "https://github.com/"+repo+".git")
					continue
				}
			}
			b.Errf("devbox-agent: agent won't get %s, which %s/.flox includes: it isn't one of your git checkouts, "+
				"and the config's checkouts don't name a repository for it. Flox still activates (manifest.lock holds the include), "+
				"but agent's git hooks can't reach it.", p, t)
		}
	}
	return pairs
}

// repoAt is the repository the config's checkouts put at rel, or "".
func repoAt(cfg *config.Config, rel string) string {
	for r, p := range cfg.Checkouts {
		if p == rel {
			return r
		}
	}
	return ""
}
