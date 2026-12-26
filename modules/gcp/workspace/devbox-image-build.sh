#!/bin/bash
# The devbox image's build, as the startup script of a throwaway VM that
# scripts/devbox-image creates from stock Ubuntu. That VM has no service
# account, so nothing here can act in Google Cloud. Its metadata carries:
#   devbox-packages   devbox-packages.sh
#   teleport-version  the cluster's Teleport version
#   devbox-envs       a gzipped tar, base64: NAME/.flox/{env.json,env/manifest.*}
#                     for devbox-base and each mapped repository's environment
#   devbox-image      the image's name, and devbox-source its git commit
# It installs the packages, builds every environment into the Nix store, cleans
# up what mustn't be in an image, reports through a guest attribute
# (devbox-image/status: done, or failed: and why) and powers off.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

md=http://metadata.google.internal/computeMetadata/v1/instance
get() { curl -fsS -H 'Metadata-Flavor: Google' "$md/attributes/$1"; }
status() {
  curl -fsS -X PUT -H 'Metadata-Flavor: Google' --data "$1" \
    "$md/guest-attributes/devbox-image/status" >/dev/null || true
}

# A startup script runs at every boot: build once only.
[ ! -e /var/lib/devbox-image-built ] || exit 0
trap 'status "failed: line $LINENO (serial console has the log)"; poweroff' ERR
status running

get devbox-packages >/usr/local/sbin/devbox-packages
chmod 0755 /usr/local/sbin/devbox-packages
apt-get update
apt-get -y full-upgrade
/usr/local/sbin/devbox-packages "$(get teleport-version)"

# Each environment from its lock alone (includes come locked in it), as root,
# so its packages are in the store. The directories stay: their links in
# .flox/run keep the packages from Nix's garbage collector. devbox-base must
# build; a repository's environment that fails is reported, not fatal.
envs=/var/lib/devbox/image-envs
rm -rf "$envs" && install -d -m 0755 "$envs"
get devbox-envs | base64 -d | tar -xz -C "$envs" --no-same-owner
built=() failed=()
for d in "$envs"/*/; do
  n=$(basename "$d")
  if timeout 45m flox -q activate -d "$d" -- true; then
    built+=("$n")
  else
    [ "$n" != devbox-base ] || { status "failed: devbox-base didn't build"; poweroff; exit 1; }
    failed+=("$n")
    echo "devbox-image: $n's environment didn't build" >&2
  fi
done

# What a VM from this image runs on: the boot script starts and configures
# the services itself.
systemctl disable docker.socket docker.service teleport 2>/dev/null || true
install -d -m 0755 /etc/devbox
jq -n --arg image "$(get devbox-image)" --arg source "$(get devbox-source)" \
  --arg teleport "$(get teleport-version)" --arg built "$(date -u +%FT%TZ)" \
  --args '{image: $image, source: $source, teleport: $teleport, built: $built,
    environments: $ARGS.positional}' "${built[@]}" >/etc/devbox/image.json
echo "devbox-image: built ${built[*]}${failed:+; failed ${failed[*]}}"

# Nothing of this VM's own: caches, logs, its SSH host keys and identity
# (cloud-init makes new ones on each VM from the image).
apt-get -y autoremove --purge
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* /var/lib/docker /var/lib/teleport
rm -rf /root/.cache/flox /root/.local/state/flox
journalctl --rotate && journalctl --vacuum-time=1s
touch /var/lib/devbox-image-built
cloud-init clean --logs --machine-id --seed
rm -f /etc/ssh/ssh_host_*
sync
status "done${failed:+ (environments that failed: ${failed[*]})}"
poweroff
