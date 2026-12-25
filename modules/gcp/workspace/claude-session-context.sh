#!/bin/sh
# Claude Code SessionStart hook (machine-wide, from managed settings).
#
# As an agent user (the agents group): give Claude its identity's access
# summary, /etc/devbox/agent-access/<identity>.md, which the boot script
# renders from agent_identities (agent-access.md.tftpl): its kubeconfig and
# Kubernetes groups, the repositories it may change or only read, its Google
# service account, and how its PRs get merged. The .json next to it is that
# summary as hook output, JSON-encoded by Terraform.
#
# As dev: warn you, and tell Claude, that this session holds your identities.
# A warning rather than a block: you run Claude as dev on purpose sometimes.
# What it prevents is the accident, an agent session started with plain
# `claude` that then pushes and opens PRs as you.
if id -nG | grep -qw agents; then
  user=$(id -un)
  identity=${user#agent-}
  hook=/etc/devbox/agent-access/$identity.json
  if [ -r "$hook" ]; then
    cat "$hook"
  else
    # User names are agent-<identity>: letters, digits and hyphens, so they
    # need no JSON escaping.
    cat <<JSON
{
  "hookSpecificOutput": {
    "hookEventName": "SessionStart",
    "additionalContext": "You run as the devbox user $user, the coding agents' identity $identity. Its access summary ($hook) is missing, so you don't know what it can reach: tell the user before relying on any access, and don't work around what's refused."
  }
}
JSON
  fi
  exit 0
fi
[ "$(id -u)" = 2000 ] || exit 0
cat <<'JSON'
{
  "systemMessage": "This Claude session runs as dev: it can use your forwarded SSH key, your git identity and your gh, gcloud and tsh logins. For agent work, exit and run: devbox-agent -C <your checkout>",
  "hookSpecificOutput": {
    "hookEventName": "SessionStart",
    "additionalContext": "This session runs as the devbox user dev, which is the human user. Anything it pushes, commits, opens or authenticates is done as them: their forwarded SSH key, their git identity, their gh, gcloud and tsh logins. Coding agents are meant to run as a separate agent user, started with `devbox-agent -C <checkout>`, which pushes as the GitHub App's bot. Before any git push, PR, issue comment, credential login or other action that leaves this machine, confirm with the user that they mean to act as themselves. If the task is ordinary agent work, suggest they restart it with devbox-agent -C instead."
  }
}
JSON
