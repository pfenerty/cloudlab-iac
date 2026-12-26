#!/bin/bash
# devbox-repo OWNER/REPO: get a mapped repository ready for you and its agent.
#
# 1. Your clone, at the path /etc/devbox/checkouts gives it (as in ~/code on
#    the Mac), and the clones its Flox environment includes by path (such as
#    ../common), found the same way. Over SSH through your forwarded agent
#    (tsh ssh -A, a Rex pane); without one, public repositories over HTTPS.
#    Clones that exist are left alone.
# 2. Its Flox environment, activated once so it's built before you enter it.
# 3. If an agent identity has the repository among its defaults
#    (/etc/devbox/agent-repos), that identity's own clone and environment,
#    through devbox-agent -C (the GitHub App, never your key).
#
# A repository /etc/devbox/checkouts doesn't name is refused, as devbox-agent
# -C refuses one that's no identity's. `devbox up --repo` on the Mac runs this.
set -euo pipefail

checkouts=/etc/devbox/checkouts
agent_repos=/etc/devbox/agent-repos

repo=$(tr '[:upper:]' '[:lower:]' <<<"${1:-}")
repo=${repo%.git}
[[ $repo =~ ^[a-z0-9][a-z0-9-]*/[a-z0-9._-]+$ ]] ||
  { echo "usage: devbox-repo OWNER/REPO" >&2; exit 2; }
[ "$(id -un)" = dev ] || { echo "devbox-repo: run it as dev" >&2; exit 1; }

path_of() { awk -v r="$1" 'tolower($1) == r { print $2; exit }' "$checkouts"; }
repo_at() { awk -v p="$1" '$2 == p { print $1; exit }' "$checkouts"; }

rel=$(path_of "$repo")
[ -n "$rel" ] || {
  echo "devbox-repo: $repo isn't mapped (/etc/devbox/checkouts). Add it to the" \
    "workspace's checkouts, or an identity's repos, and apply." >&2
  exit 1
}

if ssh-add -l >/dev/null 2>&1; then via=ssh; else via=https; fi
clone() { # REPO REL
  local dir=$HOME/$2
  [ ! -e "$dir/.git" ] || return 0
  mkdir -p "$(dirname "$dir")"
  if [ $via = ssh ]; then
    git clone -q "git@github.com:$1.git" "$dir"
  else
    GIT_TERMINAL_PROMPT=0 git clone -q "https://github.com/$1.git" "$dir" || {
      echo "devbox-repo: couldn't clone $1 over HTTPS (private? connect with a" \
        "forwarded agent: tsh ssh -A, or a Rex pane)" >&2
      return 1
    }
  fi
  echo "devbox-repo: cloned $1 into ~/$2"
}

# Yours, then what its environment includes by path, and theirs in turn.
clone "$repo" "$rel"
pending=("$HOME/$rel") seen=" $HOME/$rel "
while [ ${#pending[@]} -gt 0 ]; do
  top=${pending[0]}
  pending=("${pending[@]:1}")
  manifest=$top/.flox/env/manifest.toml
  [ -f "$manifest" ] || continue
  while IFS= read -r inc; do
    p=$(realpath -m "$top/$inc")
    case $seen in *" $p "*) continue ;; esac
    seen+="$p "
    r=$(repo_at "${p#"$HOME"/}")
    if [ -n "$r" ] && clone "$r" "${p#"$HOME"/}"; then
      pending+=("$p")
    elif [ ! -e "$p" ]; then
      echo "devbox-repo: $top's environment includes $p, which no mapped repository fills" >&2
    fi
  done < <(sed -nE -e '/^[[:space:]]*#/d' \
    -e 's/.*[{,][[:space:]]*dir[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$manifest")
done

if [ -f "$HOME/$rel/.flox/env/manifest.toml" ]; then
  flox -q activate -d "$HOME/$rel" -- true
  echo "devbox-repo: ~/$rel's environment is ready"
fi

identity=$(awk -v r="$repo" 'tolower($1) == r { print $2; exit }' "$agent_repos" 2>/dev/null || true)
if [ -n "$identity" ]; then
  devbox-agent -C "$HOME/$rel" true
  echo "devbox-repo: identity $identity has its clone and environment (devbox-agent -C ~/$rel)"
else
  echo "devbox-repo: no agent identity has $repo among its repos; only your clone"
fi
