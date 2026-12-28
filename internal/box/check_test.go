package box

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestReportCounts(t *testing.T) {
	var buf bytes.Buffer
	r := &report{w: &buf}
	r.ok("a")
	r.warn("b")
	r.fail("c %d", 1)
	r.count([]byte("  FAIL  x\n  warn  y\n  ok    z\n"))
	if r.fails != 2 || r.warns != 2 {
		t.Errorf("fails %d warns %d", r.fails, r.warns)
	}
	if buf.String() != "  ok    a\n  warn  b\n  FAIL  c 1\n" {
		t.Errorf("%q", buf.String())
	}
}

func TestSandboxRequired(t *testing.T) {
	f := newFakeBox(t, root)
	for settings, want := range map[string]bool{
		`{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false}}`:  true,
		`{"sandbox":{"enabled":true,"failIfUnavailable":true}}`:                                   false,
		`{"sandbox":{"enabled":true,"failIfUnavailable":false,"allowUnsandboxedCommands":false}}`: false,
		`not json`: false,
	} {
		f.file("/s.json", settings, 0o644)
		if got := sandboxRequired(f.Path("/s.json")); got != want {
			t.Errorf("%s: %v", settings, got)
		}
	}
}

func TestHasCredentialHidesIt(t *testing.T) {
	if !hasCredential("username=x\npassword=s3cret\n") || hasCredential("username=x\npassword=\n") || hasCredential("") {
		t.Error("hasCredential")
	}
}

func TestCheckReExecsThroughSudo(t *testing.T) {
	f := newFakeBox(t, dev)
	f.main("devbox-check", "--wait")
	if strings.Join(f.execArgv, " ") != "sudo /usr/local/bin/devbox box devbox-check --wait" {
		t.Errorf("argv %v", f.execArgv)
	}
}

// healthyRoot answers every root check the way a good box does.
func healthyRoot(t *testing.T) *fakeBox {
	f := newFakeBox(t, root).withConfig(sampleConfig(t))
	f.answer("systemctl show -p ActiveState --value google-startup-scripts.service", "inactive\n", nil)
	f.answer("systemctl show -p Result --value google-startup-scripts.service", "success\n", nil)
	f.file("/etc/devbox/image.json", `{"image":"devbox-image-1"}`, 0o644)
	f.file("/run/devbox/boot-installs", "", 0o644)
	f.answer("getent group nixbld", "nixbld:x:30000:\n", nil)
	f.answer("sudo -n -l -U dev /usr/bin/true", "", errExit1)
	f.answer("id -nG dev", "dev\n", nil)
	f.file("/etc/claude-code/managed-settings.json", `{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false}}`, 0o644)
	f.answer("runuser -l dev -c command -v claude", devClaudePath+"\n", nil)
	f.answer("nix --extra-experimental-features nix-command config show trusted-users", "root\n", nil)
	for _, name := range []string{"main", "docs"} {
		f.answer("runuser -l agent-"+name+" -c '/usr/local/bin/devbox' box devbox-check --as-agent '"+name+"'", "  ok    from "+name+"\n", nil)
	}
	return f
}

func TestCheckHealthyBox(t *testing.T) {
	f := healthyRoot(t)
	if code := f.main("devbox-check"); code != 0 {
		t.Fatalf("exit %d:\n%s", code, f.out.String())
	}
	out := f.out.String()
	for _, want := range []string{
		"box\n  ok    boot script finished",
		"image devbox-image-1: boot installed no packages",
		"metadata firewall covers nixbld (30000)",
		"identity docs (agent-docs)\n  ok    tbot running\n  ok    from docs",
		"devbox-check: 0 failed, 1 warnings", // dev has no tbot unit here
	} {
		if !strings.Contains(out, want) {
			t.Errorf("output lacks %q:\n%s", want, out)
		}
	}
	if !f.ran("iptables -C OUTPUT -m owner --gid-owner agents --suppl-groups -d 169.254.169.254 -j REJECT") ||
		!f.ran("ip6tables -C OUTPUT -m owner --uid-owner 2000 -d fd20:ce::254 -j REJECT") {
		t.Errorf("firewall checks: %v", f.runs)
	}
}

func TestCheckFailures(t *testing.T) {
	f := healthyRoot(t)
	f.answer("sudo -n -l -U dev /usr/bin/true", "", nil)
	f.answer("id -nG dev", "dev docker\n", nil)
	f.answer("systemctl is-active -q teleport", "", errExit1)
	f.answer("iptables -C OUTPUT -m owner --uid-owner 2000 -d 169.254.169.254 -j REJECT", "", errExit1)
	f.answer("runuser -l agent-main -c '/usr/local/bin/devbox' box devbox-check --as-agent 'main'", "  FAIL  from main\n", nil)
	if code := f.main("devbox-check"); code != 1 {
		t.Fatalf("exit %d", code)
	}
	for _, want := range []string{
		"FAIL  dev may run any command as root",
		"FAIL  dev is in the docker or sudo group: dev docker",
		"FAIL  Teleport node not running",
		"FAIL  metadata firewall misses dev",
		"devbox-check: 5 failed",
	} {
		if !strings.Contains(f.out.String(), want) {
			t.Errorf("output lacks %q:\n%s", want, f.out.String())
		}
	}
}

func TestCheckAsAgent(t *testing.T) {
	refused := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	refused.Close() // connection refused, as the firewall does
	tokeninfo := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r.ParseForm()
		if r.Form.Get("access_token") == "ya29.agent" {
			w.Write([]byte(`{"email":"devbox-agent-main@example-project.iam.gserviceaccount.com"}`))
		}
	}))
	defer tokeninfo.Close()
	oldMeta, oldInfo := metadataProbeURL, tokenInfoURL
	metadataProbeURL, tokenInfoURL = refused.URL, tokeninfo.URL
	defer func() { metadataProbeURL, tokenInfoURL = oldMeta, oldInfo }()

	f := newFakeBox(t, agentMain).withConfig(sampleConfig(t))
	f.Environ = []string{"PATH=" + AgentBinDir + ":/bin:/home/agent-main/.local/state/devbox-base/.flox/run/bin"}
	f.file(AgentBinDir+"/gh", "", 0o755)
	for _, tool := range append(requiredTools, "bwrap", "socat") {
		if tool != "gh" {
			f.file("/home/agent-main/.local/state/devbox-base/.flox/run/bin/"+tool, "", 0o755)
		}
	}
	f.file("/home/agent-main/.kube/config", "", 0o600)
	f.answer("gh api installation/repositories --jq .total_count", "2\n", nil)
	f.answer("devbox-agent-env gcloud auth print-access-token", "ya29.agent\n", nil)
	f.answer("git credential fill", "protocol=https\nhost=github.com\nusername=x-access-token\npassword=ghs\n", nil)
	f.answer("devbox-agent-env kubectl auth can-i get pods -A", "yes\n", nil)
	f.answer("devbox-agent-env kubectl auth can-i get secrets -A", "no\n", nil)

	if code := f.main("devbox-check", "--as-agent", "main"); code != 0 {
		t.Fatalf("exit %d", code)
	}
	out := f.out.String()
	if strings.Contains(out, "FAIL") || strings.Contains(out, "warn") {
		t.Errorf("not all ok:\n%s", out)
	}
	if strings.Contains(out, "ya29") || strings.Contains(out, "password") {
		t.Errorf("printed a credential:\n%s", out)
	}
	// gcloud and kubectl ran under hostile credential variables.
	for _, line := range []string{"devbox-agent-env gcloud auth print-access-token", "devbox-agent-env kubectl auth can-i get pods -A"} {
		if !contains(f.runEnvs[line], "KUBECONFIG=/nonexistent") || !contains(f.runEnvs[line], "GOOGLE_APPLICATION_CREDENTIALS=/nonexistent") {
			t.Errorf("%s env %v", line, f.runEnvs[line])
		}
	}
	if f.stdins["git credential fill"] != "protocol=https\nhost=github.com\n\n" {
		t.Errorf("git credential stdin %q", f.stdins["git credential fill"])
	}
}

func TestCheckAsAgentFailures(t *testing.T) {
	answering := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	defer answering.Close()
	old := metadataProbeURL
	metadataProbeURL = answering.URL
	defer func() { metadataProbeURL = old }()

	f := newFakeBox(t, agentMain).withConfig(sampleConfig(t))
	f.HTTP = answering.Client()
	f.Environ = []string{"PATH=/bin", "KUBECONFIG=/x"}
	f.answer("git credential fill", "", errExit1)
	f.main("devbox-check", "--as-agent", "main")
	for _, want := range []string{
		"FAIL  metadata server answered (HTTP 200)",
		"FAIL  GitHub: gh is missing, not the devbox wrapper",
		"FAIL  credentials: the login sets KUBECONFIG",
		"FAIL  git: no github.com credentials",
		"FAIL  tools missing: flox git gh",
	} {
		if !strings.Contains(f.out.String(), want) {
			t.Errorf("output lacks %q:\n%s", want, f.out.String())
		}
	}
}

// nftListing is `nft list table inet devbox-metadata` as a NixOS box
// prints it (nix/metadata-firewall.nix, with the sample config's agents).
func nftListing(*testing.T) string {
	return `table inet devbox-metadata {
	chain output {
		type filter hook output priority filter; policy accept;
		ip daddr 169.254.169.254 meta skuid { 2000, 2001, 2002 } reject with icmp port-unreachable
		ip6 daddr fd20:ce::254 meta skuid { 2000, 2001, 2002 } reject with icmpv6 port-unreachable
		ip daddr 169.254.169.254 meta skgid 30000 reject with icmp port-unreachable
		ip6 daddr fd20:ce::254 meta skgid 30000 reject with icmpv6 port-unreachable
	}
}
`
}

func TestNftRejects(t *testing.T) {
	listing := nftListing(t)
	uids, gids := nftRejects(listing, "skuid"), nftRejects(listing, "skgid")
	for _, u := range []string{"2000", "2001", "2002"} {
		if !uids[u] {
			t.Errorf("uid %s not covered: %v", u, uids)
		}
	}
	if !gids["30000"] || len(gids) != 1 {
		t.Errorf("gids %v", gids)
	}
	// A rule over one family only covers nobody.
	v4only := "ip daddr 169.254.169.254 meta skuid 2003 reject with icmp port-unreachable\n"
	if nftRejects(v4only, "skuid")["2003"] {
		t.Error("IPv4 alone counted")
	}
	// Nor does a rule that doesn't reject.
	accept := "ip daddr 169.254.169.254 meta skuid 2004 accept\nip6 daddr fd20:ce::254 meta skuid 2004 accept\n"
	if nftRejects(accept, "skuid")["2004"] {
		t.Error("accept counted")
	}
}

// healthyNixOS answers every root check the way a good NixOS box does.
func healthyNixOS(t *testing.T) *fakeBox {
	f := newFakeBox(t, root).withConfig(sampleConfig(t))
	f.file("/etc/NIXOS", "", 0o644)
	f.file("/run/current-system/nixos-version", "26.11.20261223.a70507a\n", 0o644)
	f.answer("systemctl show -p ActiveState --value devbox-setup.service", "active\n", nil)
	f.answer("systemctl show -p Result --value devbox-setup.service", "success\n", nil)
	f.answer("journalctl -b -u devbox-setup -o cat --no-pager", "devbox-rebuild: already running /nix/store/x-nixos-system\n", nil)
	f.answer("nft list table inet devbox-metadata", nftListing(t), nil)
	f.answer("getent group nixbld", "nixbld:x:30000:\n", nil)
	f.answer("sudo -n -l -U dev /usr/bin/true", "", errExit1)
	f.answer("id -nG dev", "dev\n", nil)
	f.file("/etc/claude-code/managed-settings.json", `{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false}}`, 0o644)
	f.answer("runuser -l dev -c command -v claude", devClaudePath+"\n", nil)
	f.answer("nix --extra-experimental-features nix-command config show trusted-users", "root\n", nil)
	for _, name := range []string{"main", "docs"} {
		f.answer("runuser -l agent-"+name+" -c '/usr/local/bin/devbox' box devbox-check --as-agent '"+name+"'", "  ok    from "+name+"\n", nil)
	}
	return f
}

func TestCheckHealthyNixOS(t *testing.T) {
	f := healthyNixOS(t)
	if code := f.main("devbox-check"); code != 0 {
		t.Fatalf("exit %d:\n%s", code, f.out.String())
	}
	out := f.out.String()
	for _, want := range []string{
		"box\n  ok    boot setup finished\n  ok    NixOS 26.11.20261223.a70507a\n  ok    boot rebuild downloaded nothing",
		"ok    metadata firewall covers agents",
		"ok    metadata firewall covers nixbld (30000)",
		"ok    metadata firewall covers dev",
		"devbox-check: 0 failed, 1 warnings", // dev has no tbot unit here
	} {
		if !strings.Contains(out, want) {
			t.Errorf("output lacks %q:\n%s", want, out)
		}
	}
	for _, line := range f.runs {
		if strings.HasPrefix(line, "iptables") || strings.Contains(line, "google-startup-scripts") {
			t.Errorf("ran %q on NixOS", line)
		}
	}
}

func TestCheckNixOSFailures(t *testing.T) {
	f := healthyNixOS(t)
	f.answer("systemctl show -p ActiveState --value devbox-setup.service", "failed\n", nil)
	f.answer("systemctl show -p Result --value devbox-setup.service", "exit-code\n", nil)
	f.answer("journalctl -b -u devbox-setup -o cat --no-pager",
		"copying path '/nix/store/a-lndir-1.0.5' from 'https://cache.nixos.org'...\n"+
			"copying path '/nix/store/b-texinfo-7.2' from 'https://cache.nixos.org'...\n"+
			"building '/nix/store/c-etc.drv'...\n", nil)
	// agent-docs (2002) and dev left out; nixbld still covered.
	f.answer("nft list table inet devbox-metadata", strings.ReplaceAll(nftListing(t), "{ 2000, 2001, 2002 }", "2001"), nil)
	f.main("devbox-check")
	for _, want := range []string{
		"FAIL  boot setup: failed, exit-code (journalctl -u devbox-setup)",
		"warn  boot rebuild downloaded 2 paths",
		"FAIL  metadata firewall misses agents: agent-docs",
		"ok    metadata firewall covers nixbld (30000)",
		"FAIL  metadata firewall misses dev",
	} {
		if !strings.Contains(f.out.String(), want) {
			t.Errorf("output lacks %q:\n%s", want, f.out.String())
		}
	}

	g := healthyNixOS(t)
	g.answer("nft list table inet devbox-metadata", "", errExit1)
	g.main("devbox-check")
	if !strings.Contains(g.out.String(), "FAIL  metadata firewall: no nftables table devbox-metadata") {
		t.Errorf("no table:\n%s", g.out.String())
	}
}

func TestCheckAsAgentNixOSTools(t *testing.T) {
	refused := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	refused.Close()
	old := metadataProbeURL
	metadataProbeURL = refused.URL
	defer func() { metadataProbeURL = old }()

	f := newFakeBox(t, agentMain).withConfig(sampleConfig(t))
	f.file("/etc/NIXOS", "", 0o644)
	f.Environ = []string{"PATH=" + AgentBinDir + ":" + strings.TrimSuffix(systemBin, "/") + ":/home/agent-main/.local/bin"}
	f.file(AgentBinDir+"/gh", "", 0o755)
	for _, tool := range append(requiredTools, "bwrap", "socat") {
		if tool == "gh" {
			continue
		}
		dir := systemBin
		if tool == "claude" {
			dir = "/home/agent-main/.local/bin/" // shadowing the image's
		}
		f.file(dir+tool, "", 0o755)
	}
	f.main("devbox-check", "--as-agent", "main")
	out := f.out.String()
	if !strings.Contains(out, "FAIL  not from the image: claude") {
		t.Errorf("output:\n%s", out)
	}
	if strings.Contains(out, "devbox-base") {
		t.Errorf("mentions devbox-base on NixOS:\n%s", out)
	}
}
