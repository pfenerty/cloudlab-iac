#!/bin/sh
# Claude Code SessionStart hook (machine-wide, from managed settings): when
# Claude runs as dev, warn you and tell Claude that this session holds your
# identities. Silent for agent and everyone else.
#
# A warning rather than a block: you run Claude as dev on purpose sometimes.
# What it prevents is the accident, an agent session started with plain
# `claude` that then pushes and opens PRs as you.
[ "$(id -u)" = 2000 ] || exit 0
cat <<'JSON'
{
  "systemMessage": "This Claude session runs as dev: it can use your forwarded SSH key, your git identity and your gh, gcloud and tsh logins. For agent work, exit and run: devbox-agent -C <your checkout>",
  "hookSpecificOutput": {
    "hookEventName": "SessionStart",
    "additionalContext": "This session runs as the devbox user dev, which is the human user. Anything it pushes, commits, opens or authenticates is done as them: their forwarded SSH key, their git identity, their gh, gcloud and tsh logins. Coding agents are meant to run as the separate user agent, started with `devbox-agent -C <checkout>`, which pushes as the GitHub App's bot. Before any git push, PR, issue comment, credential login or other action that leaves this machine, confirm with the user that they mean to act as themselves. If the task is ordinary agent work, suggest they restart it with devbox-agent -C instead."
  }
}
JSON
