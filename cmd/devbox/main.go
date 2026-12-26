// Command devbox drives the cloud dev workspace (modules/gcp/workspace) from
// the Mac, and in time runs its helpers on the VM (docs/adr/0001).
package main

import (
	"context"
	"os"
	"os/exec"
	"os/signal"
	"time"

	"github.com/pfenerty/cloudlab-iac/internal/cli"
	"github.com/pfenerty/cloudlab-iac/internal/cloud"
	"github.com/pfenerty/cloudlab-iac/internal/teleport"
)

// version is set at release builds (-ldflags "-X main.version=...").
var version = "dev"

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()

	s := cli.SettingsFromEnv(os.Getenv)
	app := &cli.App{
		Settings: s,
		Version:  version,
		Cloud: func(ctx context.Context) (cloud.Cloud, error) {
			return cloud.New(ctx, s.Project, s.Zone, s.Name)
		},
		Teleport:      teleport.TSH{Stdin: os.Stdin, Stdout: os.Stdout, Stderr: os.Stderr},
		LookPath:      exec.LookPath,
		ReadFile:      cli.ReadFileOrStdin(os.Stdin),
		Stdin:         os.Stdin,
		Out:           os.Stdout,
		Err:           os.Stderr,
		Sleep:         time.Sleep,
		Now:           time.Now,
		ProbeAttempts: 90,
		ProbeInterval: 10 * time.Second,
	}
	code := app.Run(ctx, os.Args[1:])
	stop()
	os.Exit(code)
}
