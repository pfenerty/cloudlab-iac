#!/bin/bash
# claude, as dev: Claude Code doesn't run as you on this box. Coding agents
# run as agent identities (devbox-agent), each with its own Linux user,
# Google identity, GitHub App token and sandbox; a Claude session as dev
# would hold your forwarded SSH key and your gh, gcloud and tsh logins.
#
# In a checkout, this starts Claude as the identity for that repo, in its own
# clone (devbox-agent -C, which picks the identity by the repo's origin).
# Elsewhere it refuses. First on dev's PATH (/etc/profile.d/devbox-dev-claude.sh).
# A guardrail, not a wall: it keeps a habit, a script or a Rex shortcut from
# starting Claude with your logins.
set -euo pipefail

if top=$(git rev-parse --show-toplevel 2>/dev/null); then
  exec /usr/local/bin/devbox-agent -C "$top" claude "$@"
fi

cat >&2 <<'MSG'
claude: Claude Code runs as an agent identity on this box, not as dev.
  In a checkout:   devbox-agent -C ~/code/REPO       (or plain claude from inside it)
  Any identity:    devbox-agent --as NAME claude
  The identities:  devbox-agent --list
MSG
exit 1
