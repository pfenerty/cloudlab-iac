#!/bin/bash
# devbox-agent-env CMD...: run CMD with nothing in the environment that could
# redirect the agent user's credentials.
#
# The credentials live in the tools' own config files, at paths no Flox
# activation touches (lab-9v1.2): git's credential helper in /etc/gitconfig,
# gcloud's credential_file_override in ~/.config/gcloud, the Google SDKs'
# ~/.config/gcloud/application_default_credentials.json, and kubectl's
# ~/.kube/config. A Flox environment may still set variables that take
# precedence over those files ([vars] or a hook), so devbox-agent-workspace
# runs `flox activate -- devbox-agent-env CMD`, and this unsets them after
# activation. Only gh's token is still a wrapper on PATH, so its directory
# goes back in front. The tools themselves still come from the environment:
# the gh wrapper runs the first other gh on PATH.
unset KUBECONFIG GOOGLE_APPLICATION_CREDENTIALS GH_TOKEN GITHUB_TOKEN \
  GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_CONFIG_NOSYSTEM GIT_ASKPASS \
  CLOUDSDK_CONFIG CLOUDSDK_ACTIVE_CONFIG_NAME
for v in $(compgen -e | grep -E '^(CLOUDSDK_(AUTH_|CORE_PROJECT$|CORE_ACCOUNT$)|GIT_CONFIG_(COUNT|KEY_|VALUE_))'); do
  unset "$v"
done
d=/usr/local/lib/devbox-agent/bin
if [ -d "$d" ]; then
  p=$d
  IFS=: read -ra dirs <<<"$PATH"
  for x in "${dirs[@]}"; do [ "$x" = "$d" ] || p+=":$x"; done
  export PATH=$p
fi
unset d p dirs x v
exec "$@"
