package box

import (
	"context"
	"fmt"
	"io"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const (
	idleCountFile  = "/run/devbox-idle.count"
	idleCPUFile    = "/run/devbox-idle.claude-cpu"
	keepaliveFile  = "/home/dev/.devbox-keepalive"
	keepaliveFor   = 4 * time.Hour
	idleCheckEvery = 5 // minutes, the timer's interval
)

// shellComm matches a terminal's foreground process that is only a shell at
// its prompt (or sudo/su/runuser, whose command gets a pts of its own).
var shellComm = regexp.MustCompile(`^(-?(ba|z|da|fi|k)?sh|nu|sudo|su|runuser|login)$`)

// Idle is devbox-idle, run as root every 5 minutes by a timer. Busy means
// any of: a login session, a Teleport session, a non-shell program in the
// foreground of a terminal, claude processes that used CPU since the last
// check, 5-minute load above 0.3, or ~dev/.devbox-keepalive touched in the
// last 4 hours. After the config's idle minutes in a row, power off; the
// next `devbox up` makes a fresh VM. A hard cap of max_uptime_hours catches a
// forgotten keepalive.
func Idle(ctx context.Context, b *Box, _ []string) error {
	cfg, err := b.Config()
	if err != nil {
		return err
	}
	log := func(msg string) {
		_ = b.Run(ctx, Cmd{Name: "logger", Args: []string{"-t", "devbox-idle", msg}})
	}
	poweroff := func(why string) error {
		log(why + ", powering off")
		return b.Run(ctx, Cmd{Name: "shutdown", Args: []string{"-h", "now"}})
	}

	if up, err := os.ReadFile(b.Path("/proc/uptime")); err == nil {
		if secs, ok := uptimeSeconds(string(up)); ok && secs > cfg.Idle.MaxUptimeHours*3600 {
			return poweroff("max uptime reached")
		}
	}

	busy := ""
	if out, err := b.Output(ctx, Cmd{Name: "who", Stderr: io.Discard}); err == nil && strings.TrimSpace(string(out)) != "" {
		busy = "login session"
	}
	if b.Quiet(ctx, "pgrep", "-f", "/bin/teleport exec$") {
		busy = "teleport session"
	}
	if la, err := os.ReadFile(b.Path("/proc/loadavg")); err == nil && loadBusy(string(la)) {
		busy = "load"
	}
	if fi, err := os.Stat(b.Path(keepaliveFile)); err == nil && b.Now().Sub(fi.ModTime()) < keepaliveFor {
		busy = "keepalive"
	}
	// A program in the foreground of any terminal (Rex pane, Teleport or
	// SSH). An attached Rex app alone doesn't count: the Mac's app reconnects
	// at boot and stays attached.
	if out, err := b.Output(ctx, Cmd{Name: "ps", Args: []string{"-e", "-o", "pgid=,tpgid=,tty=,comm="}, Stderr: io.Discard}); err == nil && foregroundBusy(string(out)) {
		busy = "foreground program"
	}
	// Cumulative CPU seconds of every claude process, against last time.
	if out, err := b.Output(ctx, Cmd{Name: "ps", Args: []string{"-C", "claude", "-o", "times="}, Stderr: io.Discard}); err == nil || len(out) == 0 {
		cpu := sumTimes(string(out))
		last := readInt(b.Path(idleCPUFile))
		_ = os.WriteFile(b.Path(idleCPUFile), []byte(strconv.Itoa(cpu)+"\n"), 0o644)
		if cpu > last+2 {
			busy = "claude"
		}
	}

	if busy != "" {
		log("busy: " + busy)
		return os.WriteFile(b.Path(idleCountFile), []byte("0\n"), 0o644)
	}
	n := readInt(b.Path(idleCountFile)) + 1
	if err := os.WriteFile(b.Path(idleCountFile), []byte(strconv.Itoa(n)+"\n"), 0o644); err != nil {
		return err
	}
	log(fmt.Sprintf("idle check %d", n))
	if n*idleCheckEvery >= cfg.Idle.Minutes {
		return poweroff(fmt.Sprintf("idle for %d minutes", cfg.Idle.Minutes))
	}
	return nil
}

// uptimeSeconds is /proc/uptime's first field, whole seconds.
func uptimeSeconds(s string) (int, bool) {
	f := strings.Fields(s)
	if len(f) == 0 {
		return 0, false
	}
	whole, _, _ := strings.Cut(f[0], ".")
	n, err := strconv.Atoi(whole)
	return n, err == nil
}

// loadBusy reports whether /proc/loadavg's 5-minute load is above 0.3.
func loadBusy(s string) bool {
	f := strings.Fields(s)
	if len(f) < 2 {
		return false
	}
	v, err := strconv.ParseFloat(f[1], 64)
	return err == nil && v > 0.3
}

// foregroundBusy reports whether `ps -e -o pgid=,tpgid=,tty=,comm=` shows a
// process leading its pts's foreground group that isn't a shell at its
// prompt.
func foregroundBusy(ps string) bool {
	for _, line := range strings.Split(ps, "\n") {
		f := strings.Fields(line)
		if len(f) < 4 {
			continue
		}
		pgid, tpgid, tty, comm := f[0], f[1], f[2], strings.Join(f[3:], " ")
		if strings.HasPrefix(tty, "pts/") && pgid == tpgid && !shellComm.MatchString(comm) {
			return true
		}
	}
	return false
}

// sumTimes adds `ps -o times=` (cumulative CPU seconds per process).
func sumTimes(ps string) int {
	total := 0
	for _, f := range strings.Fields(ps) {
		if n, err := strconv.Atoi(f); err == nil {
			total += n
		}
	}
	return total
}

func readInt(path string) int {
	data, err := os.ReadFile(path)
	if err != nil {
		return 0
	}
	n, _ := strconv.Atoi(strings.TrimSpace(string(data)))
	return n
}
