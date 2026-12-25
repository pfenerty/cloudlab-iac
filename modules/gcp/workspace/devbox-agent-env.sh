#!/bin/bash
# devbox-agent-env CMD...: run CMD with the agent user's credentials in front.
#
# A Flox environment may put its own gh, kubectl or gcloud first on PATH, and
# set variables in [vars] or a hook. Auth mustn't depend on either, so
# devbox-agent-workspace runs `flox activate -- devbox-agent-env CMD`: after
# activation, this puts /usr/local/lib/devbox-agent/bin (the gh wrapper and
# git's credential helper) first on PATH again and re-exports the identity's
# Google and Kubernetes settings, from the same profile scripts a login uses.
# The tools themselves still come from the environment: the gh wrapper runs
# the first other gh on PATH.
# Unset first, so an environment's value can't survive where the identity has
# none (an identity without a kubeconfig, say).
unset KUBECONFIG GOOGLE_APPLICATION_CREDENTIALS GH_TOKEN GITHUB_TOKEN
for v in $(compgen -e | grep -E '^CLOUDSDK_(AUTH_|CORE_PROJECT$|CORE_ACCOUNT$)'); do
  unset "$v"
done
for f in /etc/profile.d/devbox-agent-github.sh /etc/profile.d/devbox-agent-gcp.sh; do
  # shellcheck source=/dev/null
  [ -r "$f" ] && . "$f"
done
exec "$@"
