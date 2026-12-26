// Package box is the devbox tool's VM side: the helpers the workspace's boot
// script embedded as bash (lab-9v1.4), one subcommand each. The binary is
// installed once and linked under each helper's old name (devbox-agent,
// devbox-check, git-credential-devbox-github, ...); Main dispatches on the
// name it was run as, so units, profiles and habits keep working.
//
// Every helper reads the deployment from /etc/devbox/config.json, the
// devbox-config document `devbox-setup` copies there from the metadata
// server at boot (agents can't reach the metadata server themselves).
//
// Box holds everything a helper touches outside its own logic (files,
// processes, users, the network, the clock) so the tests can fake it.
package box

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/pfenerty/cloudlab-iac/internal/config"
)

// ConfigPath is where devbox-setup leaves the config document.
const ConfigPath = "/etc/devbox/config.json"

// AgentBinDir holds the agents' credential helpers: the gh wrapper and git's
// credential helper.
const AgentBinDir = "/usr/local/lib/devbox-agent/bin"

// User is who a helper runs as.
type User struct {
	Name   string
	UID    int
	Home   string
	Groups []string
}

// InGroup reports whether the user is in group g.
func (u User) InGroup(g string) bool { return slices.Contains(u.Groups, g) }

// IsAgent reports whether the user is an agent user (the agents group).
func (u User) IsAgent() bool { return u.InGroup("agents") }

// Cmd is a process to run.
type Cmd struct {
	Name string
	Args []string
	Dir  string
	// Env nil: the helper's own environment.
	Env    []string
	Stdin  io.Reader
	Stdout io.Writer
	Stderr io.Writer
}

// Box is a helper's world.
type Box struct {
	// Self is this binary's path, for helpers that re-run it.
	Self string

	// Root prefixes every absolute path a helper reads or writes ("" on
	// the VM; a temporary directory in tests).
	Root string

	User    User
	Environ []string
	Stdin   io.Reader
	Stdout  io.Writer
	Stderr  io.Writer

	// Run runs a process and waits for it.
	Run func(ctx context.Context, c Cmd) error
	// Exec replaces this process (syscall.Exec), looking argv[0] up on
	// PATH in env when it has no slash.
	Exec func(argv []string, env []string) error
	// LookupUser finds a user by name.
	LookupUser func(name string) (User, error)
	// Chdir changes the working directory (before an Exec).
	Chdir func(dir string) error

	HTTP *http.Client
	Now  func() time.Time
	// Sleep waits (devbox-check --wait).
	Sleep func(time.Duration)

	cfg *config.Config
}

// Path is p under Root.
func (b *Box) Path(p string) string {
	if b.Root == "" {
		return p
	}
	return filepath.Join(b.Root, p)
}

// Config loads /etc/devbox/config.json once.
func (b *Box) Config() (*config.Config, error) {
	if b.cfg != nil {
		return b.cfg, nil
	}
	data, err := os.ReadFile(b.Path(ConfigPath))
	if err != nil {
		return nil, fmt.Errorf("%w (devbox-setup writes it at boot)", err)
	}
	cfg, err := config.Parse(data, config.Options{})
	if err != nil {
		return nil, err
	}
	b.cfg = cfg
	return cfg, nil
}

// Getenv reads the helper's environment.
func (b *Box) Getenv(k string) string {
	for _, kv := range b.Environ {
		if v, ok := strings.CutPrefix(kv, k+"="); ok {
			return v
		}
	}
	return ""
}

// Output runs a process and returns its stdout; stderr goes to the
// helper's.
func (b *Box) Output(ctx context.Context, c Cmd) ([]byte, error) {
	var out bytes.Buffer
	c.Stdout = &out
	if c.Stderr == nil {
		c.Stderr = b.Stderr
	}
	err := b.Run(ctx, c)
	return out.Bytes(), err
}

// Quiet runs a process with its output discarded, and reports whether it
// succeeded.
func (b *Box) Quiet(ctx context.Context, name string, args ...string) bool {
	return b.Run(ctx, Cmd{Name: name, Args: args, Stdout: io.Discard, Stderr: io.Discard}) == nil
}

// Errf prints a helper's message on stderr.
func (b *Box) Errf(format string, a ...any) {
	fmt.Fprintf(b.Stderr, format+"\n", a...)
}

// UsageError is a wrong command line: exit 2.
type UsageError string

func (e UsageError) Error() string { return string(e) }

// ExitError ends a helper with a status and no further message.
type ExitError int

func (e ExitError) Error() string { return fmt.Sprintf("exit status %d", int(e)) }

// Helper is one subcommand.
type Helper func(ctx context.Context, b *Box, args []string) error

// Helpers maps each helper's installed name to its implementation.
var Helpers = map[string]Helper{
	"devbox-setup":                 Setup,
	"devbox-github-token":          GitHubToken,
	"git-credential-devbox-github": GitCredential,
	"gh":                           GH,
	"devbox-agent-env":             AgentEnv,
	"devbox-agent":                 Agent,
	"devbox-agent-workspace":       AgentWorkspace,
	"devbox-agent-secret":          AgentSecret,
	"devbox-idle":                  Idle,
	"devbox-check":                 Check,
	"devbox-repo":                  Repo,
	"devbox-dotfiles":              Dotfiles,
	"claude-session-context":       SessionContext,
	"claude":                       DevClaude,
}

// Names lists the helpers' names, sorted.
func Names() []string {
	names := make([]string, 0, len(Helpers))
	for n := range Helpers {
		names = append(names, n)
	}
	slices.Sort(names)
	return names
}

// Main runs helper name and returns the exit status.
func Main(ctx context.Context, b *Box, name string, args []string) int {
	h, ok := Helpers[name]
	if !ok {
		b.Errf("devbox: no on-box helper %q (helpers: %s)", name, strings.Join(Names(), ", "))
		return 2
	}
	err := h(ctx, b, args)
	var ue UsageError
	var ee ExitError
	var xe *exec.ExitError
	switch {
	case err == nil:
		return 0
	case errors.As(err, &ue):
		b.Errf("%s", string(ue))
		return 2
	case errors.As(err, &ee):
		return int(ee)
	case errors.As(err, &xe):
		return xe.ExitCode()
	default:
		b.Errf("%s: %v", name, err)
		return 1
	}
}

// OS is a Box on the real machine, as the current user.
func OS() (*Box, error) {
	u, err := currentUser()
	if err != nil {
		return nil, err
	}
	self, err := os.Executable()
	if err != nil {
		return nil, err
	}
	return &Box{
		Self:    self,
		User:    u,
		Environ: os.Environ(),
		Stdin:   os.Stdin,
		Stdout:  os.Stdout,
		Stderr:  os.Stderr,
		Run: func(ctx context.Context, c Cmd) error {
			cmd := exec.CommandContext(ctx, c.Name, c.Args...)
			cmd.Dir, cmd.Env = c.Dir, c.Env
			cmd.Stdin, cmd.Stdout, cmd.Stderr = c.Stdin, c.Stdout, c.Stderr
			if cmd.Stdout == nil {
				cmd.Stdout = os.Stdout
			}
			if cmd.Stderr == nil {
				cmd.Stderr = os.Stderr
			}
			return cmd.Run()
		},
		Exec:       execve,
		LookupUser: lookupUser,
		Chdir:      os.Chdir,
		HTTP:       &http.Client{Timeout: 30 * time.Second},
		Now:        time.Now,
		Sleep:      time.Sleep,
	}, nil
}

func execve(argv []string, env []string) error {
	bin := argv[0]
	if !strings.Contains(bin, "/") {
		path := ""
		for _, kv := range env {
			if v, ok := strings.CutPrefix(kv, "PATH="); ok {
				path = v
			}
		}
		found, err := lookPathIn(bin, path)
		if err != nil {
			return err
		}
		bin = found
	}
	return syscall.Exec(bin, argv, env)
}

func lookPathIn(file, path string) (string, error) {
	for _, dir := range filepath.SplitList(path) {
		if dir == "" {
			dir = "."
		}
		p := filepath.Join(dir, file)
		if fi, err := os.Stat(p); err == nil && fi.Mode().IsRegular() && fi.Mode()&0o111 != 0 {
			return p, nil
		}
	}
	return "", fmt.Errorf("%s: not found on PATH", file)
}

func currentUser() (User, error) {
	u, err := user.Current()
	if err != nil {
		return User{}, err
	}
	return fromOSUser(u)
}

func lookupUser(name string) (User, error) {
	u, err := user.Lookup(name)
	if err != nil {
		return User{}, err
	}
	return fromOSUser(u)
}

func fromOSUser(u *user.User) (User, error) {
	uid, err := strconv.Atoi(u.Uid)
	if err != nil {
		return User{}, err
	}
	out := User{Name: u.Username, UID: uid, Home: u.HomeDir}
	gids, err := u.GroupIds()
	if err != nil {
		return out, nil
	}
	for _, gid := range gids {
		if g, err := user.LookupGroupId(gid); err == nil {
			out.Groups = append(out.Groups, g.Name)
		}
	}
	return out, nil
}

// writeFileAtomic writes data to path through a temporary file and a
// rename, so a reader never sees half of it.
func writeFileAtomic(path string, data []byte, perm os.FileMode) error {
	tmp := path + ".new"
	if err := os.WriteFile(tmp, data, perm); err != nil {
		return err
	}
	if err := os.Chmod(tmp, perm); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}
