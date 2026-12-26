#!/bin/bash
# devbox-packages TELEPORT_VERSION: the workspace's system packages, installed
# only where missing. The devbox image (scripts/devbox-image) runs it once at
# build time; the boot script runs it on every VM, where on that image it
# finds everything and installs nothing. On a stock Ubuntu image it installs
# it all, so the workspace still boots without the image, just slower.
#
# It lists what it had to install in /run/devbox/boot-installs (devbox-check
# warns about a non-empty list: the image is missing or older than the
# template). Services stay off: the boot script configures them first.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

teleport_version=${1:?usage: devbox-packages TELEPORT_VERSION}
installed=()

# Ubuntu's packages, by a command each provides (dbus-user-session has none).
apt_wanted=()
want() { command -v "$1" >/dev/null 2>&1 || apt_wanted+=("${@:2}"); }
want docker docker.io docker-compose-v2 docker-buildx
want git git
want curl curl
want jq jq
want zsh zsh
want gh gh
want rootlesskit rootlesskit
want newuidmap uidmap
want slirp4netns slirp4netns
dpkg-query -W -f='${Status}' dbus-user-session 2>/dev/null | grep -q 'ok installed' ||
  apt_wanted+=(dbus-user-session)

# Teleport (with tbot), at exactly the cluster's version, from its own repo.
teleport_wanted=
dpkg-query -W -f='${Version}' teleport 2>/dev/null | grep -qx "$teleport_version" ||
  teleport_wanted=1
if [ -n "$teleport_wanted" ]; then
  . /etc/os-release
  curl -fsSL --retry 10 --retry-all-errors https://apt.releases.teleport.dev/gpg \
    -o /usr/share/keyrings/teleport-archive-keyring.asc
  echo "deb [signed-by=/usr/share/keyrings/teleport-archive-keyring.asc] https://apt.releases.teleport.dev/${ID} ${VERSION_CODENAME} stable/v${teleport_version%%.*}" \
    >/etc/apt/sources.list.d/teleport.list
fi

if [ ${#apt_wanted[@]} -gt 0 ] || [ -n "$teleport_wanted" ]; then
  apt-get update
  [ ${#apt_wanted[@]} -eq 0 ] || apt-get install -y "${apt_wanted[@]}"
  installed+=("${apt_wanted[@]}")
  if [ -n "$teleport_wanted" ]; then
    apt-get install -y --allow-downgrades "teleport=$teleport_version"
    installed+=("teleport=$teleport_version")
  fi
fi
# Docker's data root is on the data disk (the boot script's daemon.json), so it
# mustn't run before that's written: the boot script starts it.
if printf '%s\n' "${installed[@]}" | grep -qx docker.io; then
  systemctl disable --now docker.socket docker.service || true
fi

# Flox, and with it Nix. /nix is on the boot disk: the image holds the store.
if ! command -v flox >/dev/null; then
  curl -fsSL --retry 10 --retry-all-errors -o /tmp/flox.deb \
    "https://downloads.flox.dev/by-env/stable/deb/flox.$(uname -m)-linux.deb"
  apt-get install -y /tmp/flox.deb
  rm -f /tmp/flox.deb
  installed+=(flox)
fi
# Only root may tell the Nix daemon to trust unsigned paths or extra
# substituters. That's Nix's default; say so, so a later nix.conf can't widen
# it to the agents by accident.
grep -qx 'trusted-users = root' /etc/nix/nix.conf || echo 'trusted-users = root' >>/etc/nix/nix.conf

install -d -m 0755 /run/devbox
: >/run/devbox/boot-installs
[ ${#installed[@]} -eq 0 ] || printf '%s\n' "${installed[@]}" >/run/devbox/boot-installs
if [ ${#installed[@]} -gt 0 ]; then
  echo "devbox-packages: installed ${installed[*]}"
else
  echo "devbox-packages: nothing to install"
fi
