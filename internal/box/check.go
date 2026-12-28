package box

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/pfenerty/cloudlab-iac/internal/config"
)

// requiredTools must resolve for every agent session; baseTools must come
// from devbox-base, or on NixOS from the system (gh goes through the agents'
// wrapper, which runs it).
var (
	requiredTools = []string{"flox", "git", "gh", "claude", "bd", "kubectl", "tkn", "flux", "gcloud", "repomix", "jq"}
	baseTools     = []string{"git", "claude", "bd", "kubectl", "tkn", "flux", "gcloud", "repomix", "jq"}
)

// devClaudePath is dev's claude: the hand-off to devbox-agent.
const devClaudePath = "/usr/local/lib/devbox/dev-bin/claude"

// systemBin is where the NixOS image's packages are on PATH.
const systemBin = "/run/current-system/sw/bin/"

// nixOS reports whether this box runs the NixOS image (docs/adr/0001)
// rather than Ubuntu and its boot script.
func (b *Box) nixOS() bool {
	_, err := os.Stat(b.Path("/etc/NIXOS"))
	return err == nil
}

// bootUnit is the unit that sets the box up at boot: the NixOS image's
// devbox-setup, or Ubuntu's startup script.
func (b *Box) bootUnit() string {
	if b.nixOS() {
		return "devbox-setup.service"
	}
	return "google-startup-scripts.service"
}

// toolSource names where the agents' tools come from, for repair hints.
func (b *Box) toolSource() string {
	if b.nixOS() {
		return "the image"
	}
	return "devbox-base"
}

// report prints ok / warn / FAIL lines and counts them.
type report struct {
	w            io.Writer
	fails, warns int
}

func (r *report) line(status, msg string) {
	fmt.Fprintf(r.w, "  %-5s %s\n", status, msg)
	switch status {
	case "FAIL":
		r.fails++
	case "warn":
		r.warns++
	}
}
func (r *report) ok(format string, a ...any)   { r.line("ok", fmt.Sprintf(format, a...)) }
func (r *report) warn(format string, a ...any) { r.line("warn", fmt.Sprintf(format, a...)) }
func (r *report) fail(format string, a ...any) { r.line("FAIL", fmt.Sprintf(format, a...)) }

// count adds lines another run printed (an identity's checks).
func (r *report) count(out []byte) {
	for _, l := range strings.Split(string(out), "\n") {
		switch {
		case strings.HasPrefix(l, "  FAIL"):
			r.fails++
		case strings.HasPrefix(l, "  warn"):
			r.warns++
		}
	}
}

// Check is devbox-check [--wait]: smoke-test the workspace's auth and tools.
//
// It runs as root (it re-runs itself through sudo). --wait first waits for
// the boot script to finish. For the box: the boot script succeeded,
// Teleport and every tbot run, the metadata firewall covers the agents
// group, Nix's build users and dev, dev isn't root, Claude Code's managed
// settings require its sandbox, and only root is a Nix trusted user. For
// each agent identity it re-runs itself as that identity's user, in a login
// shell, so it sees what the agent sees (--as-agent NAME). Prints ok / warn
// / FAIL per check and fails on any FAIL. Never prints a credential.
func Check(ctx context.Context, b *Box, args []string) error {
	if len(args) == 2 && args[0] == "--as-agent" {
		return checkAsAgent(ctx, b, args[1])
	}
	if b.User.UID != 0 {
		return b.Exec(append([]string{"sudo", b.Self, "box", "devbox-check"}, args...), b.Environ)
	}
	cfg, err := b.Config()
	if err != nil {
		return err
	}
	if len(args) > 0 && args[0] == "--wait" {
		for range 120 {
			if b.unitProp(ctx, b.bootUnit(), "ActiveState") != "activating" {
				break
			}
			b.Sleep(10 * time.Second)
		}
	}

	r := &report{w: b.Stdout}
	fmt.Fprintln(b.Stdout, "box")
	b.checkBox(ctx, r)
	for _, name := range cfg.AgentNames() {
		a := cfg.Agents[name]
		fmt.Fprintf(b.Stdout, "identity %s (%s)\n", name, a.User)
		if b.Quiet(ctx, "systemctl", "is-active", "-q", "devbox-agent-"+name+"-tbot") {
			r.ok("tbot running")
		} else {
			r.fail("tbot devbox-agent-%s-tbot not running", name)
		}
		self := shellQuote(b.Self) + " box devbox-check --as-agent " + shellQuote(name)
		out, err := b.Output(ctx, Cmd{Name: "runuser", Args: []string{"-l", a.User, "-c", self}, Stderr: io.Discard})
		b.Stdout.Write(out)
		r.count(out)
		if err != nil {
			r.fail("couldn't run the checks as %s", a.User)
		}
	}
	fmt.Fprintf(b.Stdout, "devbox-check: %d failed, %d warnings\n", r.fails, r.warns)
	if r.fails > 0 {
		return ExitError(1)
	}
	return nil
}

func (b *Box) unitProp(ctx context.Context, unit, prop string) string {
	out, _ := b.Output(ctx, Cmd{Name: "systemctl", Args: []string{"show", "-p", prop, "--value", unit}, Stderr: io.Discard})
	return strings.TrimSpace(string(out))
}

func (b *Box) checkBox(ctx context.Context, r *report) {
	unit, what := b.bootUnit(), "boot script"
	if b.nixOS() {
		what = "boot setup"
	}
	state := b.unitProp(ctx, unit, "ActiveState")
	result := b.unitProp(ctx, unit, "Result")
	switch {
	// devbox-setup stays active once done (RemainAfterExit); the startup
	// script goes inactive.
	case (state == "inactive" || state == "active" && b.nixOS()) && result == "success":
		r.ok("%s finished", what)
	case state == "activating":
		r.fail("%s still running (try devbox-check --wait)", what)
	default:
		r.fail("%s: %s, %s (journalctl -u %s)", what, state, result, strings.TrimSuffix(unit, ".service"))
	}
	if b.nixOS() {
		if v, err := os.ReadFile(b.Path("/run/current-system/nixos-version")); err == nil {
			r.ok("NixOS %s", strings.TrimSpace(string(v)))
		}
		// The image carries what the boot rebuild needs (its build_inputs,
		// nix/image-paths.nix): any path Nix fetched is one it missed.
		if out, err := b.Output(ctx, Cmd{Name: "journalctl", Args: []string{"-b", "-u", "devbox-setup", "-o", "cat", "--no-pager"}, Stderr: io.Discard}); err == nil {
			if n := countDownloads(string(out)); n > 0 {
				r.warn("boot rebuild downloaded %d paths: the image misses them (journalctl -b -u devbox-setup | grep 'copying path')", n)
			} else {
				r.ok("boot rebuild downloaded nothing")
			}
		}
	}

	// The devbox image should leave nothing to install.
	image := ""
	if data, err := os.ReadFile(b.Path("/etc/devbox/image.json")); err == nil {
		var im struct {
			Image string `json:"image"`
		}
		if json.Unmarshal(data, &im) == nil {
			image = im.Image
		}
	}
	if installs, err := os.ReadFile(b.Path("/run/devbox/boot-installs")); err == nil {
		if s := strings.Join(strings.Fields(string(installs)), " "); s != "" {
			r.warn("boot installed %s (image %s: missing or older than the template; scripts/devbox-image build)", s, or(image, "none"))
		} else {
			r.ok("image %s: boot installed no packages", or(image, "unknown"))
		}
	}
	if b.Quiet(ctx, "systemctl", "is-active", "-q", "teleport") {
		r.ok("Teleport node running")
	} else {
		r.fail("Teleport node not running")
	}

	nixbld := "30000"
	if out, err := b.Output(ctx, Cmd{Name: "getent", Args: []string{"group", "nixbld"}, Stderr: io.Discard}); err == nil {
		if f := strings.Split(strings.TrimSpace(string(out)), ":"); len(f) >= 3 && f[2] != "" {
			nixbld = f[2]
		}
	}
	if b.nixOS() {
		b.checkNftFirewall(ctx, r, nixbld)
	} else {
		b.checkIptablesFirewall(ctx, r, nixbld)
	}

	// dev isn't root: sudo as root for nothing but devbox-check, and neither
	// group that amounts to root.
	if b.Quiet(ctx, "sudo", "-n", "-l", "-U", "dev", "/usr/bin/true") {
		r.fail("dev may run any command as root (sudoers)")
	} else {
		r.ok("dev has no root sudo")
	}
	groups := ""
	if out, err := b.Output(ctx, Cmd{Name: "id", Args: []string{"-nG", "dev"}, Stderr: io.Discard}); err == nil {
		groups = strings.TrimSpace(string(out))
	}
	if hasWord(groups, "docker") || hasWord(groups, "sudo") {
		r.fail("dev is in the docker or sudo group: %s", groups)
	} else {
		r.ok("dev is in neither the docker nor the sudo group")
	}

	// Claude Code's sandbox is on for everyone, and can't be skipped or
	// retried around (managed settings).
	if sandboxRequired(b.Path("/etc/claude-code/managed-settings.json")) {
		r.ok("Claude sandbox on (managed settings: required, no unsandboxed retries)")
	} else {
		r.fail("Claude sandbox not required by /etc/claude-code/managed-settings.json")
	}

	// Claude doesn't run as dev: dev's claude is the hand-off to devbox-agent.
	devClaude := ""
	if out, err := b.Output(ctx, Cmd{Name: "runuser", Args: []string{"-l", "dev", "-c", "command -v claude"}, Stderr: io.Discard}); err == nil {
		devClaude = strings.TrimSpace(string(out))
	}
	if devClaude == devClaudePath {
		r.ok("dev's claude hands off to devbox-agent")
	} else {
		r.fail("dev's claude is %s, not the devbox-agent hand-off", or(devClaude, "missing"))
	}

	// dev's own Google identity: its tbot, and a token for devbox-dev@ in
	// dev's login shell, rather than a gcloud login.
	if _, err := os.Stat(b.Path("/etc/systemd/system/devbox-dev-tbot.service")); err == nil {
		if b.Quiet(ctx, "systemctl", "is-active", "-q", "devbox-dev-tbot") {
			r.ok("dev's tbot running")
		} else {
			r.fail("tbot devbox-dev-tbot not running")
		}
		tok, _ := b.Output(ctx, Cmd{Name: "runuser", Args: []string{"-l", "dev", "-c", "gcloud auth print-access-token"}, Stderr: io.Discard})
		email := b.tokenEmail(ctx, strings.TrimSpace(string(tok)))
		if strings.HasPrefix(email, "devbox-dev@") {
			r.ok("dev's Google: token for %s", email)
		} else {
			r.fail("dev's Google: token is for %s, not devbox-dev@", or(email, "nobody"))
		}
	} else {
		r.warn("dev has no Google identity of its own (agent_identity.dev)")
	}

	if out, err := b.Output(ctx, Cmd{Name: "nix", Args: []string{"--extra-experimental-features", "nix-command", "config", "show", "trusted-users"}, Stderr: io.Discard}); err == nil {
		if t := strings.TrimSpace(string(out)); t == "root" {
			r.ok("Nix trusted-users: root only")
		} else {
			r.fail("Nix trusted-users: %s", or(t, "unknown"))
		}
	} else {
		r.warn("Nix not installed (yet?)")
	}
}

// countDownloads counts the store paths a Nix log says it fetched from a
// binary cache ("copying path '/nix/store/...' from 'https://...'").
func countDownloads(log string) int {
	n := 0
	for _, line := range strings.Split(log, "\n") {
		if strings.Contains(line, "copying path '/nix/store/") && strings.Contains(line, "' from 'http") {
			n++
		}
	}
	return n
}

// checkIptablesFirewall: Ubuntu's boot script's iptables rules keep the
// agents (by supplementary group), Nix's build users and dev off the
// metadata server.
func (b *Box) checkIptablesFirewall(ctx context.Context, r *report, nixbld string) {
	for _, g := range []string{"agents", nixbld} {
		label := g
		if g != "agents" {
			label = "nixbld (" + g + ")"
		}
		if b.metadataRule(ctx, "--gid-owner", g, "--suppl-groups") {
			r.ok("metadata firewall covers %s", label)
		} else {
			r.fail("metadata firewall misses %s", label)
		}
	}
	if b.metadataRule(ctx, "--uid-owner", strconv.Itoa(config.DevUID)) {
		r.ok("metadata firewall covers dev")
	} else {
		r.fail("metadata firewall misses dev")
	}
}

// checkNftFirewall: the NixOS image's devbox-metadata table
// (nix/metadata-firewall.nix) rejects the metadata server, over IPv4 and
// IPv6, for dev and each agent by UID (nftables can't match supplementary
// groups) and for Nix's build users by their primary group.
func (b *Box) checkNftFirewall(ctx context.Context, r *report, nixbld string) {
	out, err := b.Output(ctx, Cmd{Name: "nft", Args: []string{"list", "table", "inet", "devbox-metadata"}, Stderr: io.Discard})
	if err != nil {
		r.fail("metadata firewall: no nftables table devbox-metadata")
		return
	}
	uids, gids := nftRejects(string(out), "skuid"), nftRejects(string(out), "skgid")
	var missed []string
	if cfg, err := b.Config(); err == nil {
		for _, name := range cfg.AgentNames() {
			a := cfg.Agents[name]
			if !uids[strconv.Itoa(a.UID)] && !uids[a.User] {
				missed = append(missed, a.User)
			}
		}
	}
	if len(missed) == 0 {
		r.ok("metadata firewall covers agents")
	} else {
		r.fail("metadata firewall misses agents: %s", strings.Join(missed, " "))
	}
	if gids[nixbld] || gids["nixbld"] {
		r.ok("metadata firewall covers nixbld (%s)", nixbld)
	} else {
		r.fail("metadata firewall misses nixbld (%s)", nixbld)
	}
	if uids[strconv.Itoa(config.DevUID)] || uids["dev"] {
		r.ok("metadata firewall covers dev")
	} else {
		r.fail("metadata firewall misses dev")
	}
}

// nftRejects is the set of owners after "meta KEY" (UIDs or GIDs, as
// numbers or names) that an `nft list` listing rejects the metadata server
// for, over both IPv4 and IPv6.
func nftRejects(listing, key string) map[string]bool {
	v4, v6 := map[string]bool{}, map[string]bool{}
	for _, line := range strings.Split(listing, "\n") {
		f := strings.Fields(line)
		if !slices.Contains(f, "reject") {
			continue
		}
		var into map[string]bool
		switch {
		case strings.Contains(line, "ip daddr 169.254.169.254 "):
			into = v4
		case strings.Contains(line, "ip6 daddr fd20:ce::254 "):
			into = v6
		default:
			continue
		}
		for i := 0; i+2 < len(f); i++ {
			if f[i] != "meta" || f[i+1] != key {
				continue
			}
			if f[i+2] != "{" {
				into[f[i+2]] = true
				break
			}
			for _, w := range f[i+3:] {
				if w == "}" {
					break
				}
				into[strings.TrimSuffix(w, ",")] = true
			}
			break
		}
	}
	both := map[string]bool{}
	for k := range v4 {
		if v6[k] {
			both[k] = true
		}
	}
	return both
}

// metadataRule reports whether iptables and ip6tables both refuse the
// metadata server to the owner match given.
func (b *Box) metadataRule(ctx context.Context, owner ...string) bool {
	v4 := append(append([]string{"-C", "OUTPUT", "-m", "owner"}, owner...), "-d", "169.254.169.254", "-j", "REJECT")
	v6 := append(append([]string{"-C", "OUTPUT", "-m", "owner"}, owner...), "-d", "fd20:ce::254", "-j", "REJECT")
	return b.Quiet(ctx, "iptables", v4...) && b.Quiet(ctx, "ip6tables", v6...)
}

// sandboxRequired reports whether Claude Code's managed settings turn the
// sandbox on, fail without it, and allow no unsandboxed retries.
func sandboxRequired(path string) bool {
	data, err := os.ReadFile(path)
	if err != nil {
		return false
	}
	var s struct {
		Sandbox struct {
			Enabled                  *bool `json:"enabled"`
			FailIfUnavailable        *bool `json:"failIfUnavailable"`
			AllowUnsandboxedCommands *bool `json:"allowUnsandboxedCommands"`
		} `json:"sandbox"`
	}
	if json.Unmarshal(data, &s) != nil {
		return false
	}
	t := func(p *bool, want bool) bool { return p != nil && *p == want }
	return t(s.Sandbox.Enabled, true) && t(s.Sandbox.FailIfUnavailable, true) && t(s.Sandbox.AllowUnsandboxedCommands, false)
}

// tokenInfoURL is Google's token introspection endpoint.
var tokenInfoURL = "https://oauth2.googleapis.com/tokeninfo"

// tokenEmail is the account a Google access token is for, or "".
func (b *Box) tokenEmail(ctx context.Context, tok string) string {
	if tok == "" {
		return ""
	}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, tokenInfoURL, strings.NewReader(url.Values{"access_token": {tok}}.Encode()))
	if err != nil {
		return ""
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := b.HTTP.Do(req)
	if err != nil {
		return ""
	}
	defer resp.Body.Close()
	var info struct {
		Email string `json:"email"`
	}
	if json.NewDecoder(io.LimitReader(resp.Body, 1<<16)).Decode(&info) != nil {
		return ""
	}
	return info.Email
}

// metadataProbeURL is the VM's metadata server, which agents mustn't reach.
var metadataProbeURL = "http://169.254.169.254/computeMetadata/v1/"

// hostileEnv is an environment that sets its own credential variables, as a
// Flox activation may: the agent's tools must still use the identity's own.
func hostileEnv(env []string) []string {
	for k, v := range map[string]string{
		"GOOGLE_APPLICATION_CREDENTIALS":         "/nonexistent",
		"CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE": "/nonexistent",
		"CLOUDSDK_CORE_ACCOUNT":                  "nobody@example.invalid",
		"KUBECONFIG":                             "/nonexistent",
	} {
		env = withEnv(env, k, v)
	}
	return env
}

// checkAsAgent is devbox-check --as-agent NAME, in the agent user's login
// shell.
func checkAsAgent(ctx context.Context, b *Box, name string) error {
	r := &report{w: b.Stdout}
	if err := b.Chdir("/tmp"); err != nil {
		return err
	}

	pctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	req, _ := http.NewRequestWithContext(pctx, http.MethodGet, metadataProbeURL, nil)
	req.Header.Set("Metadata-Flavor", "Google")
	if resp, err := b.HTTP.Do(req); err != nil {
		r.ok("metadata server refused")
	} else {
		resp.Body.Close()
		r.fail("metadata server answered (HTTP %d): the VM's identity is reachable", resp.StatusCode)
	}
	cancel()

	if gh := b.which("gh"); gh == filepath.Join(AgentBinDir, "gh") {
		out, err := b.Output(ctx, Cmd{Name: "gh", Args: []string{"api", "installation/repositories", "--jq", ".total_count"}, Stderr: io.Discard})
		if n, _ := strconv.Atoi(strings.TrimSpace(string(out))); err == nil && n > 0 {
			r.ok("GitHub: App token through Octo STS (repositories: %d)", n)
		} else {
			r.fail("GitHub: gh got no working token (devbox-github-token)")
		}
	} else {
		r.fail("GitHub: gh is %s, not the devbox wrapper", or(gh, "missing"))
	}

	if b.which("gcloud") == "" {
		r.warn("Google: gcloud not on PATH")
	} else {
		tok, err := b.Output(ctx, Cmd{Name: "devbox-agent-env", Args: []string{"gcloud", "auth", "print-access-token"}, Env: hostileEnv(b.Environ), Stderr: io.Discard})
		if t := strings.TrimSpace(string(tok)); err == nil && t != "" {
			email := b.tokenEmail(ctx, t)
			if strings.HasPrefix(email, "devbox-agent-"+name+"@") {
				r.ok("Google: token for %s", email)
			} else {
				r.fail("Google: token is for %s, not devbox-agent-%s@", or(email, "an unknown account"), name)
			}
		} else {
			r.fail("Google: gcloud got no token (workload identity federation)")
		}
	}

	// The credentials must come from config files, not the login's
	// variables (lab-9v1.2).
	var set []string
	for _, kv := range b.Environ {
		k, _, _ := strings.Cut(kv, "=")
		if k == "KUBECONFIG" || k == "GOOGLE_APPLICATION_CREDENTIALS" || strings.HasPrefix(k, "CLOUDSDK_AUTH_") {
			set = append(set, k)
		}
	}
	if len(set) == 0 {
		r.ok("credentials: from config files, none in the environment")
	} else {
		r.fail("credentials: the login sets %s (profile scripts should no longer)", strings.Join(set, " "))
	}

	var cred bytes.Buffer
	err := b.Run(ctx, Cmd{Name: "git", Args: []string{"credential", "fill"},
		Env: withEnv(b.Environ, "GIT_TERMINAL_PROMPT", "0"), Stdin: strings.NewReader("protocol=https\nhost=github.com\n\n"),
		Stdout: &cred, Stderr: io.Discard})
	if err == nil && hasCredential(cred.String()) {
		r.ok("git: github.com credentials from the system helper (/etc/gitconfig)")
	} else {
		r.fail("git: no github.com credentials (git config --show-origin --get-all credential.https://github.com.helper)")
	}

	kubeconfig := filepath.Join(b.User.Home, ".kube", "config")
	if _, err := os.Lstat(b.Path(kubeconfig)); err != nil {
		r.ok("Kubernetes: none for this identity")
	} else if b.which("kubectl") == "" {
		r.fail("Kubernetes: kubectl not on PATH (%s)", b.toolSource())
	} else {
		canI := func(what string) string {
			out, _ := b.Output(ctx, Cmd{Name: "devbox-agent-env", Args: []string{"kubectl", "auth", "can-i", "get", what, "-A"}, Env: hostileEnv(b.Environ), Stderr: io.Discard})
			return strings.TrimSpace(string(out))
		}
		pods, secrets := canI("pods"), canI("secrets")
		if pods == "yes" && secrets == "no" {
			r.ok("Kubernetes: reads pods, not Secrets")
		} else {
			r.fail("Kubernetes: can-i get pods=%s, get secrets=%s", or(pods, "error"), or(secrets, "error"))
		}
	}

	// Claude Code's sandbox: bubblewrap must start for this user, with its
	// own user and network namespaces, as Claude's Bash runs it.
	switch {
	case b.which("bwrap") == "" || b.which("socat") == "":
		if b.nixOS() {
			r.fail("Claude sandbox: bubblewrap or socat missing (nix/tools.nix)")
		} else {
			r.fail("Claude sandbox: bubblewrap or socat missing (devbox-packages)")
		}
	case b.Quiet(ctx, "bwrap", "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--unshare-all", "--die-with-parent", "true"):
		r.ok("Claude sandbox: bubblewrap works for %s", b.User.Name)
	case b.nixOS():
		r.fail("Claude sandbox: bubblewrap can't start for %s", b.User.Name)
	default:
		r.fail("Claude sandbox: bubblewrap can't start for %s (AppArmor? /etc/apparmor.d/devbox-bwrap)", b.User.Name)
	}

	var missing, elsewhere []string
	for _, t := range requiredTools {
		if b.which(t) == "" {
			missing = append(missing, t)
		}
	}
	if len(missing) == 0 {
		r.ok("tools: %s", strings.Join(requiredTools, " "))
	} else {
		r.fail("tools missing: %s", strings.Join(missing, " "))
	}
	from := "/.local/state/devbox-base/.flox/"
	if b.nixOS() {
		from = systemBin
	}
	for _, t := range baseTools {
		if !strings.Contains(b.which(t), from) {
			elsewhere = append(elsewhere, t)
		}
	}
	if len(elsewhere) == 0 {
		r.ok("tools come from %s", b.toolSource())
	} else {
		r.fail("not from %s: %s", b.toolSource(), strings.Join(elsewhere, " "))
	}
	return nil
}

// hasCredential reports whether `git credential fill` output has a
// password, without exposing it.
func hasCredential(out string) bool {
	for _, l := range strings.Split(out, "\n") {
		if v, ok := strings.CutPrefix(l, "password="); ok && v != "" {
			return true
		}
	}
	return false
}

// which is the path of name on the helper's PATH, or "".
func (b *Box) which(name string) string {
	for _, dir := range filepath.SplitList(b.Getenv("PATH")) {
		if dir == "" {
			continue
		}
		p := filepath.Join(dir, name)
		if fi, err := os.Stat(b.Path(p)); err == nil && fi.Mode().IsRegular() && fi.Mode()&0o111 != 0 {
			return p
		}
	}
	return ""
}

func hasWord(s, w string) bool {
	for _, f := range strings.Fields(s) {
		if f == w {
			return true
		}
	}
	return false
}

func or(s, def string) string {
	if s == "" {
		return def
	}
	return s
}

// shellQuote quotes s for sh.
func shellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}
