#!/bin/bash
# devbox-agent-workspace REL URL [INC_REL INC_URL]... -- CMD...
#
# The agent user's half of `devbox-agent -C`: make sure it has its own clone of URL
# at ~/REL, and of each include at ~/INC_REL, then run CMD in ~/REL, inside
# its Flox environment if it has one. New clones come through the GitHub App
# (agent users' git rewrites git@github.com: to HTTPS); existing ones are only
# fetched, so the agent's branches and uncommitted work stay put.
set -euo pipefail

if ! id -nG | grep -qw agents; then
  echo "devbox-agent-workspace: for agent users alone; use devbox-agent -C" >&2
  exit 2
fi

# A path under agent's home, relative and with no . or .. parts.
safe_rel() {
  case /$1/ in
    //|*/./*|*/../*) return 1 ;;
  esac
  [[ $1 != /* ]]
}

# clone_or_fetch REL URL
clone_or_fetch() {
  local dest=$HOME/$1
  if ! safe_rel "$1"; then
    echo "devbox-agent: refusing path $1" >&2
    return 1
  fi
  if [ -d "$dest/.git" ]; then
    git -C "$dest" fetch --prune --quiet ||
      echo "devbox-agent: couldn't fetch ~/$1; using it as it is" >&2
  else
    echo "devbox-agent: cloning $2 into ~/$1" >&2
    mkdir -p "$(dirname "$dest")"
    git clone --quiet "$2" "$dest"
  fi
}

# Git hooks the way dev's dotfiles set them up: one global stub per hook that
# hands off to common's dispatcher (bd-sync, then the repo's own
# .beads/hooks/<hook>, like homelab's secret guard), or to the repo hook alone
# without common. Never a repo-local core.hooksPath, which would skip these.
hooks=$HOME/.config/git/hooks
mkdir -p "$hooks"
for hook in pre-commit prepare-commit-msg post-commit post-checkout post-merge post-rewrite pre-push; do
  cat > "$hooks/$hook.new" <<STUB
#!/bin/sh
# Written by devbox-agent-workspace; see ~/code/common/bin/git-hook-dispatch.
d="\$HOME/code/common/bin/git-hook-dispatch"
[ -x "\$d" ] && exec "\$d" $hook "\$@"
r=\$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
[ -x "\$r/.beads/hooks/$hook" ] && exec "\$r/.beads/hooks/$hook" "\$@"
exit 0
STUB
  chmod 0755 "$hooks/$hook.new"
  mv "$hooks/$hook.new" "$hooks/$hook"
done
git config --global core.hooksPath "$hooks"

if [ $# -lt 2 ]; then
  echo "usage: devbox-agent-workspace REL URL [INC_REL INC_URL]... -- CMD..." >&2
  exit 2
fi
rel=$1 url=$2
shift 2

# Includes first, so the repo's hooks and Flox environment find them. A
# missing include warns: flox will say what it lacks.
while [ $# -gt 0 ] && [ "$1" != -- ]; do
  if [ $# -lt 2 ]; then
    echo "devbox-agent: include $1 has no URL" >&2
    exit 2
  fi
  clone_or_fetch "$1" "$2" ||
    echo "devbox-agent: no ~/$1 (is the GitHub App installed on $2?)" >&2
  shift 2
done
[ "${1:-}" = -- ] && shift
[ $# -gt 0 ] || set -- claude

clone_or_fetch "$rel" "$url"
cd "$HOME/$rel"
# devbox-agent-env puts the agent's credentials back in front of anything the
# environment set (lab-njv, lab-gn6).
if [ -f .flox/env/manifest.toml ]; then
  exec flox activate -- devbox-agent-env "$@"
fi
exec devbox-agent-env "$@"
