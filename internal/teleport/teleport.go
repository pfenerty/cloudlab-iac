// Package teleport is the devbox tool's Teleport side, through tsh: the
// person's own login, with its MFA and per-session audit, so the tool holds
// no Teleport credential of its own.
package teleport

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"
	"syscall"
)

// Teleport is what the Mac side does through tsh. The CLI tests fake it.
type Teleport interface {
	// LoggedIn reports whether tsh has a valid login.
	LoggedIn(ctx context.Context) bool
	// NodeOnline reports whether a node with this hostname is registered.
	NodeOnline(ctx context.Context, hostname string) (bool, error)
	// Probe runs `true` on login@host, returning tsh's output on failure.
	Probe(ctx context.Context, login, host string) error
	// Run runs tsh with the terminal's stdin, stdout and stderr.
	Run(ctx context.Context, args ...string) error
	// Exec replaces this process with tsh.
	Exec(args ...string) error
}

// TSH is Teleport through the tsh binary on PATH.
type TSH struct {
	Stdin          io.Reader
	Stdout, Stderr io.Writer
}

func (t TSH) LoggedIn(ctx context.Context) bool {
	return exec.CommandContext(ctx, "tsh", "status").Run() == nil
}

type node struct {
	Spec struct {
		Hostname string `json:"hostname"`
	} `json:"spec"`
}

// NodeOnline lists persistent nodes, as scripts/devbox did: the label
// kind=persistent.
func (t TSH) NodeOnline(ctx context.Context, hostname string) (bool, error) {
	out, err := exec.CommandContext(ctx, "tsh", "ls", "--format=json", "kind=persistent").Output()
	if err != nil {
		return false, fmt.Errorf("tsh ls: %w", err)
	}
	return HasNode(out, hostname)
}

// HasNode reports whether tsh ls's JSON lists hostname.
func HasNode(lsJSON []byte, hostname string) (bool, error) {
	var nodes []node
	if err := json.Unmarshal(lsJSON, &nodes); err != nil {
		return false, fmt.Errorf("tsh ls: %w", err)
	}
	for _, n := range nodes {
		if n.Spec.Hostname == hostname {
			return true, nil
		}
	}
	return false, nil
}

func (t TSH) Probe(ctx context.Context, login, host string) error {
	out, err := exec.CommandContext(ctx, "tsh", "ssh", login+"@"+host, "true").CombinedOutput()
	if err != nil {
		msg := strings.TrimSpace(string(out))
		if msg == "" {
			msg = err.Error()
		}
		return errors.New(msg)
	}
	return nil
}

func (t TSH) Run(ctx context.Context, args ...string) error {
	cmd := exec.CommandContext(ctx, "tsh", args...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = t.Stdin, t.Stdout, t.Stderr
	return cmd.Run()
}

func (t TSH) Exec(args ...string) error {
	bin, err := exec.LookPath("tsh")
	if err != nil {
		return err
	}
	return syscall.Exec(bin, append([]string{"tsh"}, args...), os.Environ())
}
