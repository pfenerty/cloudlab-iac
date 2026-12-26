# shellcheck shell=sh
# devbox-base (lab-is9): the tools every session gets, from the Flox
# environment in /etc/devbox/env/devbox-base. Each user activates its own copy
# (Flox writes logs and state into the environment), refreshed when the
# shipped lock changes; the packages are shared in the Nix store. A repo's
# own environment activates on top. Named to run before the devbox-agent-*
# scripts, which put the agents' credential wrappers back in front.
# zsh logins source this natively (/etc/zsh/zprofile), not inside the
# sh-emulated /etc/profile: Flox's activation for zsh needs zsh's own syntax.
if [ -z "${devbox_zsh_skip_base:-}" ] &&
  [ -r /etc/devbox/env/devbox-base/.flox/env/manifest.lock ] && command -v flox >/dev/null 2>&1; then
  devbox_src=/etc/devbox/env/devbox-base/.flox
  devbox_dst=$HOME/.local/state/devbox-base
  if ! cmp -s "$devbox_src/env/manifest.lock" "$devbox_dst/.flox/env/manifest.lock"; then
    rm -rf "$devbox_dst"
    mkdir -p "$devbox_dst/.flox/env"
    cp "$devbox_src/env.json" "$devbox_dst/.flox/"
    cp "$devbox_src/env/manifest.toml" "$devbox_src/env/manifest.lock" "$devbox_dst/.flox/env/"
  fi
  # -q: no "You are now using..." at every login; errors still show.
  eval "$(flox -q activate -d "$devbox_dst" -m run)"
  unset devbox_src devbox_dst
fi
