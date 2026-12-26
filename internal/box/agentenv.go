package box

import (
	"context"
	"path/filepath"
	"regexp"
	"strings"
)

// credentialVars are the variables that would take precedence over an agent
// user's credential config files (lab-9v1.2), or redirect git's config.
var credentialVars = regexp.MustCompile(`^(KUBECONFIG|GOOGLE_APPLICATION_CREDENTIALS|GH_TOKEN|GITHUB_TOKEN|` +
	`GIT_CONFIG_GLOBAL|GIT_CONFIG_SYSTEM|GIT_CONFIG_NOSYSTEM|GIT_ASKPASS|GIT_CONFIG_COUNT|GIT_CONFIG_KEY_[0-9]+|GIT_CONFIG_VALUE_[0-9]+|` +
	`CLOUDSDK_CONFIG|CLOUDSDK_ACTIVE_CONFIG_NAME|CLOUDSDK_AUTH_[A-Z_]+|CLOUDSDK_CORE_PROJECT|CLOUDSDK_CORE_ACCOUNT)$`)

// AgentEnv is devbox-agent-env CMD...: run CMD with nothing in the
// environment that could redirect the agent user's credentials.
//
// The credentials live in the tools' own config files, which no Flox
// activation touches: git's credential helper in /etc/gitconfig, gcloud's
// credential_file_override in ~/.config/gcloud, Application Default
// Credentials' well-known file, and kubectl's ~/.kube/config. An
// environment may still set variables that override those files, so
// devbox-agent-workspace runs `flox activate -- devbox-agent-env CMD` and
// this unsets them after activation. gh takes its token only from the
// environment, so its wrapper's directory goes back in front of PATH.
func AgentEnv(_ context.Context, b *Box, args []string) error {
	if len(args) == 0 {
		return UsageError("usage: devbox-agent-env CMD...")
	}
	return b.Exec(args, cleanAgentEnv(b.Environ))
}

// cleanAgentEnv drops the credential variables from env and puts the agents'
// helper directory first on PATH.
func cleanAgentEnv(env []string) []string {
	out := make([]string, 0, len(env))
	path := ""
	for _, kv := range env {
		k, v, _ := strings.Cut(kv, "=")
		switch {
		case credentialVars.MatchString(k):
		case k == "PATH":
			path = v
		default:
			out = append(out, kv)
		}
	}
	return append(out, "PATH="+frontOfPath(AgentBinDir, path))
}

// frontOfPath puts dir first on path, once.
func frontOfPath(dir, path string) string {
	parts := []string{dir}
	for _, p := range filepath.SplitList(path) {
		if p != dir {
			parts = append(parts, p)
		}
	}
	return strings.Join(parts, string(filepath.ListSeparator))
}
