// Command devbox drives the cloud dev workspace (modules/gcp/workspace) from
// the Mac, and runs its helpers on the VM (docs/adr/0001).
//
// On the VM the binary is linked under each helper's name (devbox-agent,
// devbox-check, ...; internal/box), and runs the helper it was run as.
// `devbox box NAME ARGS...` runs one by name.
package main

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"time"

	"github.com/pfenerty/cloudlab-iac/internal/box"
	"github.com/pfenerty/cloudlab-iac/internal/cli"
	"github.com/pfenerty/cloudlab-iac/internal/cloud"
	"github.com/pfenerty/cloudlab-iac/internal/teleport"
)

// version is set at release builds (-ldflags "-X main.version=...").
var version = "dev"

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()

	if name := filepath.Base(os.Args[0]); name != "devbox" {
		if _, ok := box.Helpers[name]; ok {
			os.Exit(runBox(ctx, stop, name, os.Args[1:]))
		}
	}
	if len(os.Args) > 1 && os.Args[1] == "box" {
		if len(os.Args) < 3 {
			fmt.Fprintf(os.Stderr, "usage: devbox box NAME [ARGS...]\n  helpers: %s\n", strings.Join(box.Names(), ", "))
			os.Exit(2)
		}
		os.Exit(runBox(ctx, stop, os.Args[2], os.Args[3:]))
	}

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

func runBox(ctx context.Context, stop func(), name string, args []string) int {
	b, err := box.OS()
	if err != nil {
		fmt.Fprintf(os.Stderr, "devbox: %v\n", err)
		return 1
	}
	code := box.Main(ctx, b, name, args)
	stop()
	return code
}
