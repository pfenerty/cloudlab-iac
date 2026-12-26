package box

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

var lowerRepoRe = regexp.MustCompile(`^[a-z0-9][a-z0-9-]*/[a-z0-9._-]+$`)

// Repo is devbox-repo OWNER/REPO: get a mapped repository ready for you and
// its agent.
//
//  1. Your clone, at the path the config's checkouts give it, and the clones
//     its Flox environment includes by path, found the same way. Over SSH
//     through your forwarded agent; without one, public repositories over
//     HTTPS. Clones that exist are left alone.
//  2. Its Flox environment, activated once so it's built before you enter it.
//  3. If an agent identity has the repository among its defaults, that
//     identity's own clone and environment, through devbox-agent -C.
//
// A repository the checkouts don't name is refused. `devbox up --repo` on
// the Mac runs this.
func Repo(ctx context.Context, b *Box, args []string) error {
	repo := ""
	if len(args) == 1 {
		repo = strings.TrimSuffix(strings.ToLower(args[0]), ".git")
	}
	if !lowerRepoRe.MatchString(repo) {
		return UsageError("usage: devbox-repo OWNER/REPO")
	}
	if b.User.Name != "dev" {
		return fmt.Errorf("run it as dev")
	}
	cfg, err := b.Config()
	if err != nil {
		return err
	}
	rel, ok := cfg.Checkouts[repo]
	if !ok {
		return fmt.Errorf("%s isn't mapped (the workspace's checkouts). Add it to the workspace's checkouts, or an identity's repos, and apply", repo)
	}

	viaSSH := b.Quiet(ctx, "ssh-add", "-l")
	clone := func(r, rel string) error {
		dir := filepath.Join(b.User.Home, rel)
		if _, err := os.Stat(b.Path(filepath.Join(dir, ".git"))); err == nil {
			return nil
		}
		if err := os.MkdirAll(b.Path(filepath.Dir(dir)), 0o755); err != nil {
			return err
		}
		if viaSSH {
			if err := b.Run(ctx, Cmd{Name: "git", Args: []string{"clone", "-q", "git@github.com:" + r + ".git", dir}}); err != nil {
				return err
			}
		} else {
			env := withEnv(b.Environ, "GIT_TERMINAL_PROMPT", "0")
			if err := b.Run(ctx, Cmd{Name: "git", Args: []string{"clone", "-q", "https://github.com/" + r + ".git", dir}, Env: env}); err != nil {
				return fmt.Errorf("couldn't clone %s over HTTPS (private? connect with a forwarded agent: tsh ssh -A, or a Rex pane)", r)
			}
		}
		fmt.Fprintf(b.Stdout, "devbox-repo: cloned %s into ~/%s\n", r, rel)
		return nil
	}

	// Yours, then what its environment includes by path, and theirs in turn.
	if err := clone(repo, rel); err != nil {
		return err
	}
	home := strings.TrimSuffix(b.User.Home, "/") + "/"
	top := filepath.Join(b.User.Home, rel)
	pending := []string{top}
	seen := map[string]bool{top: true}
	for len(pending) > 0 {
		t := pending[0]
		pending = pending[1:]
		incs, err := floxIncludes(b.Path(floxManifest(t)))
		if err != nil {
			b.Errf("devbox-repo: %s: %v", floxManifest(t), err)
			continue
		}
		for _, inc := range incs {
			p := resolvePath(t, inc)
			if seen[p] {
				continue
			}
			seen[p] = true
			incRel, _ := strings.CutPrefix(p, home)
			if r := repoAt(cfg, incRel); r != "" && clone(r, incRel) == nil {
				pending = append(pending, p)
			} else if _, err := os.Stat(b.Path(p)); err != nil {
				b.Errf("devbox-repo: %s's environment includes %s, which no mapped repository fills", t, p)
			}
		}
	}

	if _, err := os.Stat(b.Path(floxManifest(top))); err == nil {
		if err := b.Run(ctx, Cmd{Name: "flox", Args: []string{"-q", "activate", "-d", top, "--", "true"}}); err != nil {
			return err
		}
		fmt.Fprintf(b.Stdout, "devbox-repo: ~/%s's environment is ready\n", rel)
	}

	if identity := identityForRepo(cfg, repo); identity != "" {
		if err := b.Run(ctx, Cmd{Name: "devbox-agent", Args: []string{"-C", top, "true"}}); err != nil {
			return err
		}
		fmt.Fprintf(b.Stdout, "devbox-repo: identity %s has its clone and environment (devbox-agent -C ~/%s)\n", identity, rel)
	} else {
		fmt.Fprintf(b.Stdout, "devbox-repo: no agent identity has %s among its repos; only your clone\n", repo)
	}
	return nil
}
