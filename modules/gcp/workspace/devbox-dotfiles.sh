#!/bin/bash
# devbox-dotfiles: apply dev's dotfiles (chezmoi, from /etc/devbox/dev-dotfiles)
# once per data disk.
#
# The repository is yours and may be private, and the box holds no GitHub
# credential of yours, so this clones over SSH through the agent your session
# forwards (a Rex pane, or tsh ssh -A). zsh runs it from /etc/zsh/zprofile at an
# interactive login, before ~/.zshrc is read, so the first login already gets
# your shell; without a forwarded agent it says how to run it later. The
# tools the dotfiles expect come from devbox-base, not Homebrew. After this,
# `chezmoi update` is yours to run.
set -uo pipefail

repo=$(cat /etc/devbox/dev-dotfiles 2>/dev/null) || exit 0
[ -n "$repo" ] || exit 0
[ -d "$HOME/.local/share/chezmoi/.git" ] && [ "${1:-}" != --force ] && exit 0

if ! command -v chezmoi >/dev/null; then
  echo "devbox-dotfiles: chezmoi isn't on PATH (it comes from devbox-base)" >&2
  exit 1
fi
if ! ssh-add -l >/dev/null 2>&1; then
  echo "devbox-dotfiles: your dotfiles ($repo) need your SSH agent to clone." >&2
  echo "  Connect through Rex or with 'tsh ssh -A dev@devbox', then run: devbox-dotfiles" >&2
  exit 0
fi

echo "devbox-dotfiles: applying $repo (once per data disk)..." >&2
# --force: the box created a placeholder ~/.gitconfig (it only includes
# ~/.gitconfig.local, which the box keeps writing); the dotfiles' replaces it.
if chezmoi init --apply --force "git@github.com:$repo.git"; then
  echo "devbox-dotfiles: done. Later changes: chezmoi update" >&2
else
  echo "devbox-dotfiles: chezmoi failed; fix and run devbox-dotfiles --force" >&2
  exit 1
fi
