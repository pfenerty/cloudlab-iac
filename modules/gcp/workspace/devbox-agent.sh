#!/bin/bash
# devbox-agent: run things as an agent user, never as you.
#
#   devbox-agent [--as NAME]                   a login shell as an agent user, in its home
#                                              (/etc/devbox/agent-shell, with your
#                                              shell's look: agent-shell-files)
#   devbox-agent [--as NAME] CMD...            CMD as an agent user, in its home
#   devbox-agent [--as NAME] -C DIR [CMD...]   CMD (default: claude) in the agent
#                                              user's own clone of your checkout
#                                              DIR, inside its Flox environment
#   devbox-agent --list                        the identities, and the repos each
#                                              is the default for
#
# The agent user is agent-<identity>, one per agent identity
# (/etc/devbox/agent-identities). --as picks the identity. Otherwise -C runs as
# the identity whose default repos (/etc/devbox/agent-repos) include the
# checkout's origin, and refuses a repo that's no identity's; without -C, it
# runs as the default identity (/etc/devbox/agent-default).
#
# -C mirrors your checkout into the agent user's home at the same path
# (~/code/ocidex becomes /home/agent-<identity>/code/ocidex), cloned from the
# same remote through the
# GitHub App. It also mirrors the checkouts the repo's Flox environment
# includes by path (such as ../common), so the include resolves the same way
# and every tool the repo declares is on agent's PATH. An include you have no
# checkout of is cloned from the repository /etc/devbox/checkouts names for
# its path. Clones that already
# exist are only fetched: agent's branches and uncommitted work stay put.
#
# Only your checkouts' paths and remotes cross over, never their files: agent
# could otherwise plant hooks that later run as you, with your key.
#
# agent starts from a fresh environment: nothing of yours carries over but the
# terminal settings. Not `sudo -i`, which re-quotes the arguments and breaks
# any that hold newlines.
set -euo pipefail

identities=/etc/devbox/agent-identities
repos=/etc/devbox/agent-repos
checkouts=/etc/devbox/checkouts

list_identities() {
  local name user
  while read -r name user _; do
    printf '  %-12s %-20s %s\n' "$name" "$user" \
      "$(awk -v n="$name" '$2 == n { printf "%s%s", s, $1; s = " " }' "$repos" 2>/dev/null)"
  done <"$identities"
}

# --as NAME (or --as=NAME), before anything else.
identity=""
case ${1:-} in
  --list)
    echo "Agent identities (name, user, default repos; the default is $(cat /etc/devbox/agent-default)):"
    list_identities
    exit 0
    ;;
  --as)
    [ $# -ge 2 ] || { echo "usage: devbox-agent --as NAME ..." >&2; exit 2; }
    identity=$2
    shift 2
    ;;
  --as=*)
    identity=${1#--as=}
    shift
    ;;
esac

# set_identity NAME: the agent user and home for identity NAME.
set_identity() {
  agent_user=$(awk -v n="$1" '$1 == n { print $2 }' "$identities")
  if [ -z "$agent_user" ]; then
    echo "devbox-agent: no agent identity $1. The identities:" >&2
    list_identities >&2
    exit 2
  fi
  agent_home=$(getent passwd "$agent_user" | cut -d: -f6)
  identity=$1
}

# Your shell's look, for the agent's interactive shells: the paths in
# /etc/devbox/agent-shell-files (var.agent_shell_files: prompt, plugins,
# themes), copied from your home into the agent's at each launch. One way
# only, and tar keeps symlinks as links, so nothing they point at comes along.
sync_shell_files() {
  local f files=()
  [ -r /etc/devbox/agent-shell-files ] || return 0
  while IFS= read -r f; do
    [ -n "$f" ] && [ -e "$HOME/$f" ] && files+=("$f")
  done </etc/devbox/agent-shell-files
  [ ${#files[@]} -gt 0 ] || return 0
  tar -C "$HOME" -cf - -- "${files[@]}" 2>/dev/null |
    sudo -u "$agent_user" -- tar -C "$agent_home" -xf - --no-same-owner --no-same-permissions ||
    echo "devbox-agent: couldn't copy your shell's look into $agent_user's home" >&2
}

run_as_agent() {
  cd /
  exec sudo -u "$agent_user" -- env -i HOME="$agent_home" USER="$agent_user" LOGNAME="$agent_user" \
    SHELL=/bin/bash PATH=/usr/local/bin:/usr/bin:/bin \
    TERM="${TERM:-xterm-256color}" COLORTERM="${COLORTERM:-}" LANG="${LANG:-C.UTF-8}" \
    bash -lc 'cd ~ && exec "$@"' devbox-agent "$@"
}

if [ "${1:-}" != -C ]; then
  set_identity "${identity:-$(cat /etc/devbox/agent-default)}"
  sync_shell_files
  [ $# -gt 0 ] || set -- "$(cat /etc/devbox/agent-shell 2>/dev/null || echo /bin/bash)" -l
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

# The identity: --as, else the one whose default repos include the origin.
if [ -z "$identity" ]; then
  repo=$(sed -nE 's#^.*github\.com[:/]([^/]+/[^/]+)$#\1#p' <<<"$main_url" | sed -E 's#\.git$##' | tr '[:upper:]' '[:lower:]')
  identity=$(awk -v r="$repo" '$1 == r { print $2 }' "$repos" 2>/dev/null)
  if [ -z "$identity" ]; then
    echo "devbox-agent: ${repo:-$main_url} isn't any agent identity's default repo. Pick one with --as NAME:" >&2
    list_identities >&2
    exit 2
  fi
fi
set_identity "$identity"
echo "devbox-agent: running as $agent_user (identity $identity)" >&2
sync_shell_files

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
    if spec=$(checkout "$path" 2>/dev/null); then
      IFS=$'\t' read -r t r u <<<"$spec"
      includes+=("$r" "$u")
      pending+=("$t")
    elif [ "${path#"$HOME"/}" != "$path" ] &&
      r=$(awk -v p="${path#"$HOME"/}" '$2 == p { print $1; exit }' "$checkouts" 2>/dev/null) && [ -n "$r" ]; then
      # Not one of your checkouts, but the registry knows the repository
      # that belongs there (/etc/devbox/checkouts). Its own includes are
      # found once the agent has the clone, so they aren't followed here.
      includes+=("${path#"$HOME"/}" "https://github.com/$r.git")
    else
      echo "devbox-agent: agent won't get $path, which $top/.flox includes:" \
        "it isn't one of your git checkouts, and /etc/devbox/checkouts doesn't" \
        "name a repository for it. Flox still activates (manifest.lock holds the" \
        "include), but agent's git hooks can't reach it." >&2
    fi
  done < <(sed -nE -e '/^[[:space:]]*#/d' \
    -e 's/.*[{,][[:space:]]*dir[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$manifest")
done

run_as_agent devbox-agent-workspace "$main_rel" "$main_url" "${includes[@]}" -- "$@"
