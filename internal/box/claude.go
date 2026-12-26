package box

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/pfenerty/cloudlab-iac/internal/config"
)

// SessionContext is claude-session-context, Claude Code's SessionStart hook
// (machine-wide, from managed settings).
//
// As an agent user: give Claude its identity's access summary,
// /etc/devbox/agent-access/<identity>.json (devbox-setup renders it).
//
// As dev: Claude doesn't run as dev here (dev's claude hands off to
// devbox-agent), so this only fires if the real binary was started by path.
// Warn the human, and tell Claude, that this session holds their identities.
func SessionContext(_ context.Context, b *Box, _ []string) error {
	if b.User.IsAgent() {
		identity := agentIdentity(b.User)
		hook := filepath.Join(accessDir, identity+".json")
		if data, err := os.ReadFile(b.Path(hook)); err == nil {
			_, err := b.Stdout.Write(data)
			return err
		}
		return writeJSON(b.Stdout, map[string]any{
			"hookSpecificOutput": map[string]any{
				"hookEventName": "SessionStart",
				"additionalContext": fmt.Sprintf("You run as the devbox user %s, the coding agents' identity %s. "+
					"Its access summary (%s) is missing, so you don't know what it can reach: tell the user before "+
					"relying on any access, and don't work around what's refused.", b.User.Name, identity, hook),
			},
		})
	}
	if b.User.UID != config.DevUID {
		return nil
	}
	return writeJSON(b.Stdout, map[string]any{
		"systemMessage": "Claude Code isn't meant to run as dev on this box, and this session does: it can use your git identity " +
			"and your gh, gcloud and tsh logins. Exit and run: devbox-agent -C <your checkout>",
		"hookSpecificOutput": map[string]any{
			"hookEventName": "SessionStart",
			"additionalContext": "This session runs as the devbox user dev, which is the human user. Anything it pushes, commits, " +
				"opens or authenticates is done as them: their forwarded SSH key, their git identity, their gh, gcloud and tsh " +
				"logins. Coding agents are meant to run as a separate agent user, started with `devbox-agent -C <checkout>`, " +
				"which pushes as the GitHub App's bot. Before any git push, PR, issue comment, credential login or other action " +
				"that leaves this machine, confirm with the user that they mean to act as themselves. If the task is ordinary " +
				"agent work, suggest they restart it with devbox-agent -C instead.",
		},
	})
}

func writeJSON(w io.Writer, v any) error {
	enc := json.NewEncoder(w)
	enc.SetIndent("", "  ")
	enc.SetEscapeHTML(false)
	return enc.Encode(v)
}

const devClaudeRefusal = `claude: Claude Code runs as an agent identity on this box, not as dev.
  In a checkout:   devbox-agent -C ~/code/REPO       (or plain claude from inside it)
  Any identity:    devbox-agent --as NAME claude
  The identities:  devbox-agent --list`

// DevClaude is dev's claude: Claude Code doesn't run as you on this box. In a
// checkout, this starts Claude as the identity for that repo, in its own
// clone (devbox-agent -C). Elsewhere it refuses. A guardrail, not a wall: it
// keeps a habit, a script or a shortcut from starting Claude with your
// logins.
func DevClaude(ctx context.Context, b *Box, args []string) error {
	out, err := b.Output(ctx, Cmd{Name: "git", Args: []string{"rev-parse", "--show-toplevel"}, Stderr: io.Discard})
	if err == nil {
		top := strings.TrimSpace(string(out))
		return b.Exec(append([]string{"devbox-agent", "-C", top, "claude"}, args...), b.Environ)
	}
	b.Errf("%s", devClaudeRefusal)
	return ExitError(1)
}

// AgentSecret is devbox-agent-secret NAME: print the latest version of the
// agents' Secret Manager secret NAME, as this agent user's own identity.
// Nobody else can: the JWT behind the identity is that user's alone.
func AgentSecret(_ context.Context, b *Box, args []string) error {
	if len(args) != 1 {
		return UsageError("usage: devbox-agent-secret NAME")
	}
	cfg, err := b.Config()
	if err != nil {
		return err
	}
	identity := agentIdentity(b.User)
	if a, ok := cfg.Agents[identity]; !ok || a.User != b.User.Name {
		return UsageError(fmt.Sprintf("devbox-agent-secret: %s isn't an agent user", b.User.Name))
	}
	creds := agentCredentialsPath(identity)
	env := withEnv(b.Environ, "CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE", creds)
	return b.Exec([]string{"gcloud", "secrets", "versions", "access", "latest", "--quiet",
		"--secret=" + args[0], "--project=" + cfg.Project}, env)
}

// Dotfiles is devbox-dotfiles [--force]: apply dev's dotfiles (chezmoi, from
// the config's dev.dotfiles) once per data disk. The repository may be
// private and the box holds no GitHub credential of yours, so this clones
// over SSH through the agent your session forwards; without one it says how
// to run it later. After this, `chezmoi update` is yours to run.
func Dotfiles(ctx context.Context, b *Box, args []string) error {
	cfg, err := b.Config()
	if err != nil {
		return err
	}
	if cfg.Dev.Dotfiles == nil || *cfg.Dev.Dotfiles == "" {
		return nil
	}
	repo := *cfg.Dev.Dotfiles
	force := len(args) > 0 && args[0] == "--force"
	if fi, err := os.Stat(b.Path(filepath.Join(b.User.Home, ".local/share/chezmoi/.git"))); err == nil && fi.IsDir() && !force {
		return nil
	}
	if !b.Quiet(ctx, "sh", "-c", "command -v chezmoi") {
		return fmt.Errorf("chezmoi isn't on PATH")
	}
	if !b.Quiet(ctx, "ssh-add", "-l") {
		b.Errf("devbox-dotfiles: your dotfiles (%s) need your SSH agent to clone.", repo)
		b.Errf("  Connect through Rex or with 'tsh ssh -A dev@devbox', then run: devbox-dotfiles")
		return nil
	}
	b.Errf("devbox-dotfiles: applying %s (once per data disk)...", repo)
	// --force: the box created a placeholder ~/.gitconfig; the dotfiles'
	// replaces it.
	if err := b.Run(ctx, Cmd{Name: "chezmoi", Args: []string{"init", "--apply", "--force", "git@github.com:" + repo + ".git"}}); err != nil {
		b.Errf("devbox-dotfiles: chezmoi failed; fix and run devbox-dotfiles --force")
		return ExitError(1)
	}
	b.Errf("devbox-dotfiles: done. Later changes: chezmoi update")
	return nil
}
