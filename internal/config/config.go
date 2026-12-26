// Package config is the devbox config contract (docs/adr/0001): the JSON
// document Terraform renders (modules/gcp/workspace/config.tf) into the
// instance template's metadata as devbox-config, and that the devbox tool
// reads, on the Mac and on the VM.
//
// The document carries a major version. Additive changes keep it; anything
// else bumps it, and Parse refuses a version it doesn't know. It holds no
// secrets, only the names of Secret Manager secrets.
package config

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"path"
	"regexp"
	"sort"
	"strings"
)

// Version is the contract's major version this tool understands.
const Version = 1

// MetadataKey is the instance metadata key the document is stored under.
const MetadataKey = "devbox-config"

// DevUID is the dev user's fixed UID.
const DevUID = 2000

// Config is the whole document.
type Config struct {
	Version  int    `json:"version"`
	Name     string `json:"name"`
	Project  string `json:"project"`
	Zone     string `json:"zone"`
	DataDisk string `json:"data_disk"`

	Teleport    Teleport `json:"teleport"`
	Idle        Idle     `json:"idle"`
	JWTAudience string   `json:"jwt_audience"`

	Dev Dev `json:"dev"`

	Agents                map[string]Agent  `json:"agents"`
	AgentDefault          string            `json:"agent_default"`
	AgentShell            string            `json:"agent_shell"`
	AgentShellFiles       []string          `json:"agent_shell_files"`
	AgentKubernetesGroups map[string]string `json:"agent_kubernetes_groups"`

	// Checkouts maps OWNER/REPO (lowercase) to its clone path, relative to a
	// home directory.
	Checkouts map[string]string `json:"checkouts"`

	// GitHub is nil when agents have no GitHub access.
	GitHub *GitHub `json:"github"`

	Claude Claude `json:"claude"`
}

// Teleport is how the VM joins Teleport.
type Teleport struct {
	ProxyAddr     string `json:"proxy_addr"`
	Version       string `json:"version"`
	NodeTokenName string `json:"node_token_name"`
}

// Idle is when the VM powers itself off.
type Idle struct {
	Minutes        int `json:"minutes"`
	MaxUptimeHours int `json:"max_uptime_hours"`
}

// Dev is the person's user on the box.
type Dev struct {
	Shell    string    `json:"shell"`
	Dotfiles *string   `json:"dotfiles"`
	Git      *DevGit   `json:"git"`
	Identity *Identity `json:"identity"`
}

// DevGit is dev's git identity and signing key.
type DevGit struct {
	Name       string `json:"name"`
	Email      string `json:"email"`
	SigningKey string `json:"signing_key"`
}

// Identity is a Teleport bot and the Google identity its JWTs federate to.
type Identity struct {
	BotName          string          `json:"bot_name"`
	TokenName        string          `json:"token_name"`
	SPIFFEPath       string          `json:"spiffe_path"`
	JWTPath          string          `json:"jwt_path"`
	CredentialConfig json.RawMessage `json:"credential_config"`
	ServiceAccount   *string         `json:"service_account"`
}

// Agent is one agent identity: a Linux user, its bot, and its grants.
type Agent struct {
	User             string          `json:"user"`
	UID              int             `json:"uid"`
	Home             string          `json:"home"`
	BotName          string          `json:"bot_name"`
	TokenName        string          `json:"token_name"`
	RunDir           string          `json:"run_dir"`
	SPIFFEPath       string          `json:"spiffe_path"`
	JWTPath          string          `json:"jwt_path"`
	CredentialConfig json.RawMessage `json:"credential_config"`
	ServiceAccount   *string         `json:"service_account"`
	Repos            []string        `json:"repos"`
	// Kubernetes maps a Teleport kube cluster to the groups it acts as there.
	Kubernetes map[string][]string `json:"kubernetes"`
	// Kubeconfig is empty when the identity has no Kubernetes access.
	Kubeconfig string `json:"kubeconfig"`
	// GitHub is the identity's Octo STS grants, per owner.
	GitHub map[string]GitHubGrant `json:"github"`
	// GitHubPolicies maps OWNER/REPO (lowercase) to the Octo STS policy
	// whose token covers it.
	GitHubPolicies map[string]string `json:"github_policies"`
}

// GitHubGrant is what an identity's tokens for one owner may do.
type GitHubGrant struct {
	Repositories []string          `json:"repositories"`
	Permissions  map[string]string `json:"permissions"`
	Read         []string          `json:"read"`
}

// GitHub is how agents reach GitHub: Octo STS and the App it mints for.
type GitHub struct {
	AppSlug      string  `json:"app_slug"`
	STSURL       string  `json:"sts_url"`
	STSAudience  string  `json:"sts_audience"`
	DefaultOwner string  `json:"default_owner"`
	Reviewer     *string `json:"reviewer"`
}

// Claude is how Claude Code runs for every user.
type Claude struct {
	// Auth is "subscription" or "api_key".
	Auth                   string          `json:"auth"`
	ManagedSettings        json.RawMessage `json:"managed_settings"`
	SandboxWrite           []string        `json:"sandbox_write"`
	AnthropicAPIKeySecret  *string         `json:"anthropic_api_key_secret"`
	ClaudeOAuthTokenSecret *string         `json:"claude_oauth_token_secret"`
}

// Options control parsing.
type Options struct {
	// Strict refuses fields the schema doesn't know. CI parses Terraform's
	// render strictly, so the two can't drift; the tool itself doesn't, so a
	// newer document with additive fields still works.
	Strict bool
}

// Parse decodes and validates a document.
func Parse(data []byte, opts Options) (*Config, error) {
	var probe struct {
		Version *int `json:"version"`
	}
	if err := json.Unmarshal(data, &probe); err != nil {
		return nil, fmt.Errorf("devbox config: %w", err)
	}
	if probe.Version == nil {
		return nil, errors.New("devbox config: no version")
	}
	if *probe.Version != Version {
		return nil, fmt.Errorf("devbox config: version %d, this tool understands %d", *probe.Version, Version)
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	if opts.Strict {
		dec.DisallowUnknownFields()
	}
	var c Config
	if err := dec.Decode(&c); err != nil {
		return nil, fmt.Errorf("devbox config: %w", err)
	}
	if _, err := dec.Token(); err != io.EOF {
		return nil, errors.New("devbox config: trailing data after the document")
	}
	if err := c.Validate(); err != nil {
		return nil, err
	}
	return &c, nil
}

var (
	nameRe      = regexp.MustCompile(`^[a-z][a-z0-9-]{4,28}[a-z0-9]$`)
	identityRe  = regexp.MustCompile(`^[a-z][a-z0-9-]{0,14}[a-z0-9]$`)
	repoRe      = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$`)
	ownerRe     = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9-]{0,38}$`)
	relPathRe   = regexp.MustCompile(`^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$`)
	shells      = map[string]bool{"/bin/bash": true, "/usr/bin/zsh": true}
	claudeAuths = map[string]bool{"subscription": true, "api_key": true}
)

// Validate checks the invariants the tool relies on. It returns every
// problem it finds, joined.
func (c *Config) Validate() error {
	var errs []error
	bad := func(format string, a ...any) { errs = append(errs, fmt.Errorf(format, a...)) }

	if !nameRe.MatchString(c.Name) {
		bad("name %q: 6-30 lowercase alphanumerics and hyphens", c.Name)
	}
	if c.Project == "" {
		bad("project is empty")
	}
	if c.Zone == "" {
		bad("zone is empty")
	}
	if c.DataDisk == "" {
		bad("data_disk is empty")
	}
	if c.Teleport.ProxyAddr == "" || c.Teleport.NodeTokenName == "" {
		bad("teleport: proxy_addr and node_token_name are required")
	}
	if c.Idle.Minutes <= 0 || c.Idle.MaxUptimeHours <= 0 {
		bad("idle: minutes and max_uptime_hours must be positive")
	}
	if !shells[c.Dev.Shell] {
		bad("dev.shell %q: /bin/bash or /usr/bin/zsh", c.Dev.Shell)
	}
	if !shells[c.AgentShell] {
		bad("agent_shell %q: /bin/bash or /usr/bin/zsh", c.AgentShell)
	}
	if c.Dev.Dotfiles != nil && !repoRe.MatchString(*c.Dev.Dotfiles) {
		bad("dev.dotfiles %q: OWNER/REPO", *c.Dev.Dotfiles)
	}
	if c.Dev.Identity != nil {
		if err := c.Dev.Identity.validate("dev.identity"); err != nil {
			errs = append(errs, err)
		}
	}

	if len(c.Agents) == 0 {
		bad("agents: at least one identity")
	}
	uids := map[int]string{}
	repoOwner := map[string]string{}
	for _, name := range c.AgentNames() {
		a := c.Agents[name]
		where := "agents." + name
		if !identityRe.MatchString(name) {
			bad("%s: names are 2-16 lowercase alphanumerics and hyphens", where)
		}
		if a.User != "agent-"+name {
			bad("%s: user %q, want agent-%s", where, a.User, name)
		}
		if a.UID < 2001 || a.UID > 2099 {
			bad("%s: uid %d outside 2001-2099", where, a.UID)
		}
		if other, dup := uids[a.UID]; dup {
			bad("%s: uid %d is also %s's", where, a.UID, other)
		}
		uids[a.UID] = name
		if !path.IsAbs(a.Home) || !path.IsAbs(a.RunDir) || !path.IsAbs(a.JWTPath) {
			bad("%s: home, run_dir and jwt_path must be absolute", where)
		}
		if a.Kubeconfig != "" && !path.IsAbs(a.Kubeconfig) {
			bad("%s: kubeconfig must be absolute", where)
		}
		if len(a.Kubernetes) > 0 && a.Kubeconfig == "" {
			bad("%s: has Kubernetes clusters but no kubeconfig", where)
		}
		if a.BotName == "" || a.TokenName == "" || a.SPIFFEPath == "" {
			bad("%s: bot_name, token_name and spiffe_path are required", where)
		}
		if !json.Valid(a.CredentialConfig) || string(a.CredentialConfig) == "null" {
			bad("%s: credential_config must be a JSON object", where)
		}
		for _, r := range a.Repos {
			if !repoRe.MatchString(r) {
				bad("%s: repo %q: OWNER/REPO", where, r)
			}
			if other, dup := repoOwner[strings.ToLower(r)]; dup {
				bad("%s: repo %s is also the default for %s", where, r, other)
			}
			repoOwner[strings.ToLower(r)] = name
		}
		for owner := range a.GitHub {
			if !ownerRe.MatchString(owner) {
				bad("%s: GitHub owner %q", where, owner)
			}
		}
		for r, p := range a.GitHubPolicies {
			if r != strings.ToLower(r) || !repoRe.MatchString(r) {
				bad("%s: github_policies key %q: lowercase OWNER/REPO", where, r)
			}
			if p != name && p != name+"-read" {
				bad("%s: github_policies[%s] = %q, want %s or %s-read", where, r, p, name, name)
			}
		}
	}
	if _, ok := c.Agents[c.AgentDefault]; !ok {
		bad("agent_default %q isn't one of agents", c.AgentDefault)
	}
	for _, f := range c.AgentShellFiles {
		if !relPathRe.MatchString(f) || hasDotPart(f) {
			bad("agent_shell_files %q: a relative path, no . or .. parts", f)
		}
	}
	for r, p := range c.Checkouts {
		if r != strings.ToLower(r) || !repoRe.MatchString(r) {
			bad("checkouts key %q: lowercase OWNER/REPO", r)
		}
		if !relPathRe.MatchString(p) || hasDotPart(p) {
			bad("checkouts[%s] = %q: a relative path, no . or .. parts", r, p)
		}
	}
	if g := c.GitHub; g != nil {
		if g.AppSlug == "" || g.DefaultOwner == "" {
			bad("github: app_slug and default_owner are required")
		}
		if !strings.HasPrefix(g.STSURL, "https://") {
			bad("github.sts_url %q: https:// only", g.STSURL)
		}
	}
	if !claudeAuths[c.Claude.Auth] {
		bad("claude.auth %q: subscription or api_key", c.Claude.Auth)
	}
	switch {
	case c.Claude.Auth == "subscription" && c.Claude.ClaudeOAuthTokenSecret == nil:
		bad("claude: auth subscription needs claude_oauth_token_secret")
	case c.Claude.Auth == "api_key" && c.Claude.AnthropicAPIKeySecret == nil:
		bad("claude: auth api_key needs anthropic_api_key_secret")
	}
	if len(c.Claude.ManagedSettings) > 0 && !json.Valid(c.Claude.ManagedSettings) {
		bad("claude.managed_settings isn't JSON")
	}

	if len(errs) > 0 {
		return fmt.Errorf("devbox config: %w", errors.Join(errs...))
	}
	return nil
}

func (i *Identity) validate(where string) error {
	if i.BotName == "" || i.TokenName == "" || i.SPIFFEPath == "" || !path.IsAbs(i.JWTPath) {
		return fmt.Errorf("%s: bot_name, token_name, spiffe_path and an absolute jwt_path are required", where)
	}
	if !json.Valid(i.CredentialConfig) || string(i.CredentialConfig) == "null" {
		return fmt.Errorf("%s: credential_config must be a JSON object", where)
	}
	return nil
}

func hasDotPart(p string) bool {
	for _, part := range strings.Split(p, "/") {
		if part == "." || part == ".." {
			return true
		}
	}
	return false
}

// AgentNames returns the identities' names, sorted.
func (c *Config) AgentNames() []string {
	names := make([]string, 0, len(c.Agents))
	for n := range c.Agents {
		names = append(names, n)
	}
	sort.Strings(names)
	return names
}
