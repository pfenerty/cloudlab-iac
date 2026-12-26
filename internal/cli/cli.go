// Package cli is the devbox tool's Mac side: the commands that replaced
// scripts/devbox. Google Cloud goes through internal/cloud, Teleport through
// tsh (internal/teleport); both are interfaces, so the tests fake them.
package cli

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"time"

	"github.com/pfenerty/cloudlab-iac/internal/cloud"
	"github.com/pfenerty/cloudlab-iac/internal/config"
	"github.com/pfenerty/cloudlab-iac/internal/teleport"
)

const usage = `devbox: the cloud dev workspace (modules/gcp/workspace), from your Mac

  devbox up [--repo OWNER/REPO]
                   create the VM from the latest template (or keep a running one);
                   with --repo, then get that repository ready (devbox repo)
  devbox repo OWNER/REPO
                   clone a mapped repository for you and its agent identity, and
                   build their Flox environments (devbox-repo on the VM)
  devbox down      delete the VM; the data disk stays
  devbox status    the VM, its data disk and its Teleport node (the default)
  devbox ssh [..]  tsh ssh dev@devbox, passing any extra arguments
  devbox admin     root on the box: tsh ssh devbox-admin@devbox, with MFA
  devbox check     smoke-test the box's auth and tools (devbox-check on the VM)
  devbox snapshot  take an on-demand snapshot of the data disk
  devbox tailnet   the box's Rex server on your tailnet: status, or the sign-in link
  devbox config show
                   the latest template's devbox-config document
  devbox config validate [--strict] FILE|-
                   check a devbox-config document against this tool's schema
  devbox version   this tool's version
  devbox box NAME [ARGS...]
                   on the VM: run an on-box helper (devbox-agent, devbox-check, ...),
                   which is also what the binary does when linked under that name

Needs tsh (tsh login --proxy=...) and gcloud, logged in. Settings come from
the environment (DEVBOX_PROJECT, DEVBOX_ZONE, DEVBOX_NAME, DEVBOX_LOGIN,
DEVBOX_ADMIN_LOGIN, DEVBOX_DATA_DISK), with this lab's values as defaults.
`

// Settings say which workspace the commands act on.
type Settings struct {
	Project, Zone, Name string
	// Login is dev's Teleport login; AdminLogin is root's (MFA per session).
	Login, AdminLogin string
	// DataDisk overrides the data disk's name. Empty: the template's
	// devbox-config says, else <name>-userdata.
	DataDisk string
}

// SettingsFromEnv reads the DEVBOX_* variables, with this lab's defaults.
func SettingsFromEnv(getenv func(string) string) Settings {
	get := func(k, def string) string {
		if v := getenv(k); v != "" {
			return v
		}
		return def
	}
	return Settings{
		Project:    get("DEVBOX_PROJECT", "pfenerty-cloudlab"),
		Zone:       get("DEVBOX_ZONE", "us-central1-a"),
		Name:       get("DEVBOX_NAME", "devbox"),
		Login:      get("DEVBOX_LOGIN", "dev"),
		AdminLogin: get("DEVBOX_ADMIN_LOGIN", "devbox-admin"),
		DataDisk:   getenv("DEVBOX_DATA_DISK"),
	}
}

// App runs one command.
type App struct {
	Settings Settings
	Version  string
	// Cloud connects to Google Cloud when a command first needs it.
	Cloud    func(ctx context.Context) (cloud.Cloud, error)
	Teleport teleport.Teleport
	// LookPath finds a binary on PATH (exec.LookPath).
	LookPath func(string) (string, error)
	// ReadFile reads a file ("-" is Stdin).
	ReadFile func(string) ([]byte, error)

	Stdin    io.Reader
	Out, Err io.Writer

	Sleep func(time.Duration)
	Now   func() time.Time
	// ProbeAttempts and ProbeInterval bound how long up waits for the VM to
	// accept a Teleport session.
	ProbeAttempts int
	ProbeInterval time.Duration

	cloud cloud.Cloud
}

// usageError is a wrong command line: exit 2.
type usageError string

func (e usageError) Error() string { return string(e) }

// exitError carries a remote command's exit status.
type exitError int

func (e exitError) Error() string { return fmt.Sprintf("exit status %d", int(e)) }

// Run runs the command in args (without the program name) and returns the
// process's exit status.
func (a *App) Run(ctx context.Context, args []string) int {
	err := a.run(ctx, args)
	var ue usageError
	var ee exitError
	switch {
	case err == nil:
		return 0
	case errors.As(err, &ue):
		if ue != "" {
			fmt.Fprintf(a.Err, "devbox: %s\n\n", string(ue))
		}
		fmt.Fprint(a.Err, usage)
		return 2
	case errors.As(err, &ee):
		return int(ee)
	default:
		fmt.Fprintf(a.Err, "devbox: %v\n", err)
		return 1
	}
}

func (a *App) run(ctx context.Context, args []string) error {
	cmd := "status"
	if len(args) > 0 {
		cmd, args = args[0], args[1:]
	}
	switch cmd {
	case "up", "repo", "status", "ssh", "admin", "check", "tailnet":
		if err := a.preflight(ctx, cmd); err != nil {
			return err
		}
	}
	switch cmd {
	case "up":
		return a.up(ctx, args)
	case "repo":
		if len(args) != 1 {
			return usageError("usage: devbox repo OWNER/REPO")
		}
		return a.repo(ctx, args[0])
	case "down":
		return noArgs(args, a.down, ctx)
	case "status":
		return noArgs(args, a.status, ctx)
	case "ssh":
		return a.Teleport.Exec(append(append([]string{"ssh"}, args...), a.Settings.Login+"@"+a.Settings.Name)...)
	case "admin":
		return a.Teleport.Exec(append(append([]string{"ssh"}, args...), a.Settings.AdminLogin+"@"+a.Settings.Name)...)
	case "check":
		return a.check(ctx, args...)
	case "snapshot":
		return noArgs(args, a.snapshot, ctx)
	case "tailnet":
		return noArgs(args, a.tailnet, ctx)
	case "config":
		return a.config(ctx, args)
	case "version":
		fmt.Fprintln(a.Out, a.Version)
		return nil
	case "help", "-h", "--help":
		fmt.Fprint(a.Out, usage)
		return nil
	default:
		return usageError(fmt.Sprintf("unknown command %q", cmd))
	}
}

func noArgs(args []string, f func(context.Context) error, ctx context.Context) error {
	if len(args) > 0 {
		return usageError(fmt.Sprintf("unexpected arguments: %s", strings.Join(args, " ")))
	}
	return f(ctx)
}

// preflight fails fast and says why, rather than wait out a loop whose probe
// can never pass.
func (a *App) preflight(ctx context.Context, cmd string) error {
	var missing []string
	for _, tool := range []string{"tsh", "gcloud"} {
		if _, err := a.LookPath(tool); err != nil {
			missing = append(missing, tool)
		}
	}
	if len(missing) > 0 {
		return fmt.Errorf("not on PATH: %s\n  tsh comes from this repo's Flox env: run 'flox activate' first, or 'flox activate -- devbox %s'",
			strings.Join(missing, " "), cmd)
	}
	if !a.Teleport.LoggedIn(ctx) {
		return errors.New("no valid Teleport login. Run: tsh login --proxy=teleport.pfenerty.dev")
	}
	return nil
}

func (a *App) gce(ctx context.Context) (cloud.Cloud, error) {
	if a.cloud == nil {
		c, err := a.Cloud(ctx)
		if err != nil {
			return nil, err
		}
		a.cloud = c
	}
	return a.cloud, nil
}

func (a *App) up(ctx context.Context, args []string) error {
	repo := ""
	switch {
	case len(args) == 0:
	case len(args) == 2 && args[0] == "--repo":
		repo = args[1]
	case len(args) == 1 && strings.HasPrefix(args[0], "--repo="):
		repo = strings.TrimPrefix(args[0], "--repo=")
	default:
		return usageError("usage: devbox up [--repo OWNER/REPO]")
	}
	if repo != "" && !repoRe.MatchString(repo) {
		return usageError("usage: devbox up --repo OWNER/REPO")
	}
	c, err := a.gce(ctx)
	if err != nil {
		return err
	}
	name := a.Settings.Name
	state, err := c.InstanceStatus(ctx)
	if err != nil {
		return err
	}
	switch state {
	case "RUNNING":
		fmt.Fprintf(a.Out, "%s is already running.\n", name)
	case "":
	default:
		// Powered off by the idle check or a spot preemption. Replace it
		// rather than restart it, so every session starts from the current
		// template.
		fmt.Fprintf(a.Out, "%s is %s; replacing it with a fresh VM.\n", name, state)
		if err := c.DeleteInstance(ctx); err != nil {
			return err
		}
		state = ""
	}
	if state == "" {
		template, err := c.LatestTemplate(ctx)
		if err != nil {
			return err
		}
		if template == "" {
			return fmt.Errorf("no instance template named %s-<timestamp>; apply the workspace first", name)
		}
		fmt.Fprintf(a.Out, "Creating %s from %s...\n", name, template)
		if err := c.CreateInstance(ctx, template); err != nil {
			return err
		}
	}

	// Probe with a real session, not the node list: the node's identity is
	// on the data disk, so the previous VM's record can still be listed
	// while the new one boots.
	fmt.Fprintf(a.Out, "Waiting for %s to accept Teleport sessions", name)
	var last error
	for i := 0; i < a.ProbeAttempts; i++ {
		if last = a.Teleport.Probe(ctx, a.Settings.Login, name); last == nil {
			fmt.Fprintln(a.Out, " ready.")
			fmt.Fprintln(a.Out, "Checking auth and tools once the boot script finishes (devbox check)...")
			if err := a.check(ctx, "--wait"); err != nil {
				fmt.Fprintf(a.Err, "%s is up, but devbox check failed (above). Connect to look: devbox ssh\n", name)
				return exitError(1)
			}
			if repo != "" {
				if err := a.repo(ctx, repo); err != nil {
					return err
				}
			}
			fmt.Fprintf(a.Out, "Connect: devbox ssh   (or tsh ssh %s@%s)\n", a.Settings.Login, name)
			return nil
		}
		fmt.Fprint(a.Out, ".")
		a.Sleep(a.ProbeInterval)
	}
	fmt.Fprintln(a.Out)
	return fmt.Errorf("%s hasn't accepted a Teleport session after %s. Last error:\n  %v\nCheck its boot log:\n  gcloud compute instances get-serial-port-output %s --zone %s --project %s",
		name, time.Duration(a.ProbeAttempts)*a.ProbeInterval, last, name, a.Settings.Zone, a.Settings.Project)
}

func (a *App) down(ctx context.Context) error {
	c, err := a.gce(ctx)
	if err != nil {
		return err
	}
	state, err := c.InstanceStatus(ctx)
	if err != nil {
		return err
	}
	if state == "" {
		fmt.Fprintf(a.Out, "%s doesn't exist.\n", a.Settings.Name)
		return nil
	}
	fmt.Fprintf(a.Out, "Deleting %s (the data disk stays)...\n", a.Settings.Name)
	if err := c.DeleteInstance(ctx); err != nil {
		return err
	}
	fmt.Fprintln(a.Out, "Done.")
	return nil
}

// dataDisk is the data disk's name: DEVBOX_DATA_DISK, else the template's
// devbox-config, else <name>-userdata.
func (a *App) dataDisk(ctx context.Context, c cloud.Cloud, template string) string {
	if a.Settings.DataDisk != "" {
		return a.Settings.DataDisk
	}
	if template != "" {
		if cfg, err := c.TemplateConfig(ctx, template); err == nil && cfg != nil {
			return cfg.DataDisk
		} else if err != nil {
			fmt.Fprintf(a.Err, "devbox: %s's devbox-config: %v\n", template, err)
		}
	}
	return a.Settings.Name + "-userdata"
}

func (a *App) status(ctx context.Context) error {
	c, err := a.gce(ctx)
	if err != nil {
		return err
	}
	state, err := c.InstanceStatus(ctx)
	if err != nil {
		return err
	}
	if state == "" {
		state = "(none)"
	}
	template, err := c.LatestTemplate(ctx)
	if err != nil {
		return err
	}
	fmt.Fprintf(a.Out, "VM:        %s %s\n", a.Settings.Name, state)
	fmt.Fprintf(a.Out, "Template:  %s\n", template)
	diskName := a.dataDisk(ctx, c, template)
	if d, err := c.Disk(ctx, diskName); err != nil {
		fmt.Fprintf(a.Out, "Data disk: %s: %v\n", diskName, err)
	} else {
		fmt.Fprintf(a.Out, "Data disk: %s %d GB, attached to: %s\n", d.Name, d.SizeGB, strings.Join(d.Users, ","))
	}
	online, err := a.Teleport.NodeOnline(ctx, a.Settings.Name)
	switch {
	case err != nil:
		fmt.Fprintf(a.Out, "Teleport:  unknown (%v)\n", err)
	case online:
		fmt.Fprintln(a.Out, "Teleport:  online")
	default:
		fmt.Fprintln(a.Out, "Teleport:  not joined")
	}
	return nil
}

func (a *App) snapshot(ctx context.Context) error {
	c, err := a.gce(ctx)
	if err != nil {
		return err
	}
	template, err := c.LatestTemplate(ctx)
	if err != nil {
		return err
	}
	disk := a.dataDisk(ctx, c, template)
	snap := fmt.Sprintf("%s-manual-%s", disk, a.Now().Format("20060102-150405"))
	if err := c.Snapshot(ctx, disk, snap); err != nil {
		return err
	}
	fmt.Fprintf(a.Out, "Snapshot %s created.\n", snap)
	return nil
}

// remote runs tsh with the terminal attached and passes on its exit status.
func (a *App) remote(ctx context.Context, args ...string) error {
	err := a.Teleport.Run(ctx, args...)
	var ee *exec.ExitError
	if errors.As(err, &ee) {
		return exitError(ee.ExitCode())
	}
	return err
}

// check runs devbox-check on the VM (modules/gcp/workspace/devbox-check.sh),
// as root.
func (a *App) check(ctx context.Context, args ...string) error {
	return a.remote(ctx, append([]string{"ssh", a.Settings.Login + "@" + a.Settings.Name, "sudo", "/usr/local/sbin/devbox-check"}, args...)...)
}

var repoRe = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$`)

// repo runs devbox-repo on the VM as dev, with your SSH agent forwarded for
// your clones; the agent's come from the App.
func (a *App) repo(ctx context.Context, repo string) error {
	if !repoRe.MatchString(repo) {
		return usageError("usage: devbox repo OWNER/REPO")
	}
	return a.remote(ctx, "ssh", "-A", a.Settings.Login+"@"+a.Settings.Name, "devbox-repo", repo)
}

func (a *App) tailnet(ctx context.Context) error {
	return a.remote(ctx, "ssh", a.Settings.Login+"@"+a.Settings.Name,
		`XDG_RUNTIME_DIR=/run/user/$(id -u) ~/.local/bin/rex server status 2>&1 | grep -iE "tailscale|authenticate|ts\.net"`)
}

func (a *App) config(ctx context.Context, args []string) error {
	if len(args) == 0 {
		return usageError("usage: devbox config show | devbox config validate [--strict] FILE|-")
	}
	switch args[0] {
	case "show":
		if len(args) != 1 {
			return usageError("usage: devbox config show")
		}
		c, err := a.gce(ctx)
		if err != nil {
			return err
		}
		template, err := c.LatestTemplate(ctx)
		if err != nil {
			return err
		}
		if template == "" {
			return fmt.Errorf("no instance template named %s-<timestamp>", a.Settings.Name)
		}
		cfg, err := c.TemplateConfig(ctx, template)
		if err != nil {
			return err
		}
		if cfg == nil {
			return fmt.Errorf("%s has no %s (a template from before the contract)", template, config.MetadataKey)
		}
		return writeJSON(a.Out, cfg)
	case "validate":
		opts := config.Options{}
		rest := args[1:]
		if len(rest) > 0 && rest[0] == "--strict" {
			opts.Strict, rest = true, rest[1:]
		}
		if len(rest) != 1 {
			return usageError("usage: devbox config validate [--strict] FILE|-")
		}
		data, err := a.ReadFile(rest[0])
		if err != nil {
			return err
		}
		cfg, err := config.Parse(data, opts)
		if err != nil {
			return err
		}
		fmt.Fprintf(a.Out, "devbox-config v%d for %s: %d agent identities, %d checkouts. Valid.\n",
			cfg.Version, cfg.Name, len(cfg.Agents), len(cfg.Checkouts))
		return nil
	default:
		return usageError(fmt.Sprintf("unknown config command %q", args[0]))
	}
}

// ReadFileOrStdin reads path, or stdin for "-".
func ReadFileOrStdin(stdin io.Reader) func(string) ([]byte, error) {
	return func(path string) ([]byte, error) {
		if path == "-" {
			return io.ReadAll(stdin)
		}
		return os.ReadFile(path)
	}
}
