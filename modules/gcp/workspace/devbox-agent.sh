#!/bin/bash
# devbox-agent: run things as an agent user, never as you.
#
#   devbox-agent                   a login shell as the agent user, in its home
#   devbox-agent CMD...            CMD as the agent user, in its home
#   devbox-agent -C DIR [CMD...]   CMD (default: claude) in the agent user's own
#                                  clone of your checkout DIR, inside its Flox
#                                  environment
#
# The agent user is agent-<identity>, one per agent identity
# (/etc/devbox/agent-identities); this runs as the default one
# (/etc/devbox/agent-default).
#
# -C mirrors your checkout into the agent user's home at the same path
# (~/code/ocidex becomes /home/agent-<identity>/code/ocidex), cloned from the
# same remote through the
# GitHub App. It also mirrors the checkouts the repo's Flox environment
# includes by path (such as ../common), so the include resolves the same way
# and every tool the repo declares is on agent's PATH. Clones that already
# exist are only fetched: agent's branches and uncommitted work stay put.
#
# Only your checkouts' paths and remotes cross over, never their files: agent
# could otherwise plant hooks that later run as you, with your key.
#
# agent starts from a fresh environment: nothing of yours carries over but the
# terminal settings. Not `sudo -i`, which re-quotes the arguments and breaks
# any that hold newlines.
set -euo pipefail

identity=$(cat /etc/devbox/agent-default)
agent_user=$(awk -v n="$identity" '$1 == n { print $2 }' /etc/devbox/agent-identities)
if [ -z "$agent_user" ]; then
  echo "devbox-agent: no agent identity $identity in /etc/devbox/agent-identities" >&2
  exit 2
fi
agent_home=$(getent passwd "$agent_user" | cut -d: -f6)

run_as_agent() {
  cd /
  exec sudo -u "$agent_user" -- env -i HOME="$agent_home" USER="$agent_user" LOGNAME="$agent_user" \
    SHELL=/bin/bash PATH=/usr/local/bin:/usr/bin:/bin \
    TERM="${TERM:-xterm-256color}" COLORTERM="${COLORTERM:-}" LANG="${LANG:-C.UTF-8}" \
    bash -lc 'cd ~ && exec "$@"' devbox-agent "$@"
}

if [ "${1:-}" != -C ]; then
  [ $# -gt 0 ] || set -- bash -l
  run_as_agent "$@"
fi

if [ $# -lt 2 ]; then
  echo "usage: devbox-agent -C DIR [CMD...]" >&2
  exit 2
fi
dir=$2
shift 2
[ $# -gt 0 ] || set -- claude

# checkout PATH: "TOP<tab>REL<tab>URL" for your checkout holding PATH: its top
# directory, that directory relative to your home, and its origin.
checkout() {
  local top url
  top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || {
    echo "devbox-agent: $1 isn't in a git checkout" >&2
    return 1
  }
  case $top in
    "$HOME"/*) ;;
    *) echo "devbox-agent: $top isn't under $HOME" >&2; return 1 ;;
  esac
  url=$(git -C "$top" remote get-url origin 2>/dev/null) || {
    echo "devbox-agent: $top has no origin remote" >&2
    return 1
  }
  printf '%s\t%s\t%s\n' "$top" "${top#"$HOME"/}" "$url"
}

main=$(checkout "$dir") || exit 1
IFS=$'\t' read -r main_top main_rel main_url <<<"$main"

# The checkouts the Flox environment includes by path (`{ dir = "..." }`,
# relative to the repo), and theirs in turn, as REL URL pairs.
includes=()
seen=" $main_top "
pending=("$main_top")
while [ ${#pending[@]} -gt 0 ]; do
  top=${pending[0]}
  pending=("${pending[@]:1}")
  manifest=$top/.flox/env/manifest.toml
  [ -f "$manifest" ] || continue
  while IFS= read -r inc; do
    path=$(realpath -m "$top/$inc")
    case $seen in *" $path "*) continue ;; esac
    seen+="$path "
    if spec=$(checkout "$path"); then
      IFS=$'\t' read -r t r u <<<"$spec"
      includes+=("$r" "$u")
      pending+=("$t")
    else
      echo "devbox-agent: agent won't get $path, which $top/.flox includes." \
        "Flox still activates (manifest.lock holds the include), but agent's git" \
        "hooks can't reach it. Make it a git checkout to fix that." >&2
    fi
  done < <(sed -nE -e '/^[[:space:]]*#/d' \
    -e 's/.*[{,][[:space:]]*dir[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$manifest")
done

run_as_agent devbox-agent-workspace "$main_rel" "$main_url" "${includes[@]}" -- "$@"
