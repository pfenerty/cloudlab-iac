package box

import (
	"bytes"
	"context"
	"embed"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"text/template"

	"github.com/pfenerty/cloudlab-iac/internal/config"
)

// metadataURL is where the instance's devbox-config document is.
const metadataURL = "http://metadata.google.internal/computeMetadata/v1/instance/attributes/" + config.MetadataKey

// accessDir holds each identity's access summary.
const accessDir = "/etc/devbox/agent-access"

// agentCredentialsPath is where an identity's Google credential
// configuration goes: not a secret (it names the JWT file tbot keeps and the
// workload identity pool), readable by all.
func agentCredentialsPath(identity string) string {
	return "/etc/devbox/agent-" + identity + "-gcp-credentials.json"
}

// devCredentialsPath is dev's.
const devCredentialsPath = "/etc/devbox/dev-gcp-credentials.json"

// Setup is devbox-setup [--from FILE], as root at boot: fetch the
// devbox-config document from the metadata server (or read FILE), check it,
// and write what the other helpers read, since agents can't reach the
// metadata server:
//
//   - /etc/devbox/config.json, the document itself (no secrets in it)
//   - each identity's Google credential configuration, and dev's
//   - each identity's access summary, /etc/devbox/agent-access/<name>.md,
//     and the same as SessionStart hook output (.json)
func Setup(ctx context.Context, b *Box, args []string) error {
	var data []byte
	var err error
	switch {
	case len(args) == 0:
		data, err = fetchMetadata(ctx, b)
	case len(args) == 2 && args[0] == "--from":
		data, err = os.ReadFile(args[1])
	default:
		return UsageError("usage: devbox-setup [--from FILE]")
	}
	if err != nil {
		return err
	}
	cfg, err := config.Parse(data, config.Options{})
	if err != nil {
		return err
	}
	if err := os.MkdirAll(b.Path("/etc/devbox"), 0o755); err != nil {
		return err
	}
	if err := writeFileAtomic(b.Path(ConfigPath), data, 0o644); err != nil {
		return err
	}
	for _, name := range cfg.AgentNames() {
		if err := writeFileAtomic(b.Path(agentCredentialsPath(name)), cfg.Agents[name].CredentialConfig, 0o644); err != nil {
			return err
		}
	}
	if id := cfg.Dev.Identity; id != nil {
		if err := writeFileAtomic(b.Path(devCredentialsPath), id.CredentialConfig, 0o644); err != nil {
			return err
		}
	} else if err := os.Remove(b.Path(devCredentialsPath)); err != nil && !os.IsNotExist(err) {
		return err
	}
	return writeAccessSummaries(b, cfg)
}

func fetchMetadata(ctx context.Context, b *Box) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, metadataURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Metadata-Flavor", "Google")
	resp, err := b.HTTP.Do(req)
	if err != nil {
		return nil, fmt.Errorf("metadata server: %w", err)
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("metadata server: %s for %s (does the template carry it?)", resp.Status, config.MetadataKey)
	}
	return body, nil
}

//go:embed templates/agent-access.md.tmpl
var templates embed.FS

var accessTmpl = template.Must(template.New("agent-access.md.tmpl").Funcs(template.FuncMap{
	"join": func(s []string, sep string) string { return strings.Join(s, sep) },
	"ownerRepos": func(owner string, repos []string) string {
		out := make([]string, len(repos))
		for i, r := range repos {
			out[i] = owner + "/" + r
		}
		return strings.Join(out, ", ")
	},
	"permissions": func(p map[string]string) string {
		keys := make([]string, 0, len(p))
		for k := range p {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		out := make([]string, len(keys))
		for i, k := range keys {
			out[i] = k + ": " + p[k]
		}
		return strings.Join(out, ", ")
	},
	// Replaced per render with the config's group descriptions.
	"groupDoc": func(string) string { return "" },
}).ParseFS(templates, "templates/agent-access.md.tmpl"))

// AccessSummary renders an identity's access summary: what it can reach in
// Kubernetes, GitHub and Google Cloud, and how. Not secret: it names grants,
// not credentials.
func AccessSummary(cfg *config.Config, name string) (string, error) {
	a := cfg.Agents[name]
	data := struct {
		Name, User, Kubeconfig, AppSlug, Reviewer, ServiceAccount string
		Kubernetes                                                map[string][]string
		GitHub                                                    map[string]config.GitHubGrant
	}{
		Name: name, User: a.User, Kubeconfig: a.Kubeconfig,
		Kubernetes: a.Kubernetes,
	}
	if cfg.GitHub != nil {
		data.AppSlug = cfg.GitHub.AppSlug
		if cfg.GitHub.Reviewer != nil {
			data.Reviewer = *cfg.GitHub.Reviewer
		}
		data.GitHub = a.GitHub
	}
	if a.ServiceAccount != nil {
		data.ServiceAccount = *a.ServiceAccount
	}
	t, err := accessTmpl.Clone()
	if err != nil {
		return "", err
	}
	t.Funcs(template.FuncMap{"groupDoc": func(g string) string {
		if d, ok := cfg.AgentKubernetesGroups[g]; ok {
			return d
		}
		return "(no description; check with kubectl auth can-i --list)"
	}})
	var buf bytes.Buffer
	if err := t.Execute(&buf, data); err != nil {
		return "", err
	}
	return buf.String(), nil
}

func writeAccessSummaries(b *Box, cfg *config.Config) error {
	dir := b.Path(accessDir)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	// Only the current identities' summaries.
	old, _ := filepath.Glob(filepath.Join(dir, "*"))
	for _, f := range old {
		_ = os.Remove(f)
	}
	for _, name := range cfg.AgentNames() {
		md, err := AccessSummary(cfg, name)
		if err != nil {
			return err
		}
		if err := writeFileAtomic(filepath.Join(dir, name+".md"), []byte(md), 0o644); err != nil {
			return err
		}
		hook, err := json.Marshal(map[string]any{
			"hookSpecificOutput": map[string]any{"hookEventName": "SessionStart", "additionalContext": md},
		})
		if err != nil {
			return err
		}
		if err := writeFileAtomic(filepath.Join(dir, name+".json"), append(hook, '\n'), 0o644); err != nil {
			return err
		}
	}
	return nil
}
