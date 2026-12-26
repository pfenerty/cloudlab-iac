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

# Each environment from its lock alone (includes come locked in it), so its
# packages are in the store. A repository's manifest can carry hooks, and
# activating runs them: so each activates as devbox-image-env, a throwaway
# unprivileged user cut off from the metadata server, in a transient unit
# that can't gain privileges, sees /usr, /boot and /etc read-only, has its
# own /tmp, and is killed whole when activation ends. Nothing it leaves outside the store survives into the
# image: its copies of the environments, its home, and every file it owns
# are removed, and so is the user. Root then keeps the packages from Nix's
# garbage collector with roots of its own, taken only from the environments'
# .flox/run links that name a valid store path. devbox-base must build; a
# repository's environment that fails is reported, not fatal.
builder=devbox-image-env
builder_home=/var/lib/devbox-image-env
roots=/nix/var/nix/gcroots/devbox-image
userdel -r "$builder" 2>/dev/null || true
rm -rf "$builder_home" "$roots"
useradd --system --user-group --home-dir "$builder_home" --create-home \
  --shell /usr/sbin/nologin "$builder"
install -d -m 0755 "$roots"
envs="$builder_home/envs"
install -d -o "$builder" -g "$builder" -m 0700 "$envs"
get devbox-envs | base64 -d | runuser -u "$builder" -- tar -xz -C "$envs" --no-same-owner --no-same-permissions
builder_uid=$(id -u "$builder")
# Nor the metadata server, where it could post a status of its own.
iptables -I OUTPUT -m owner --uid-owner "$builder_uid" -d 169.254.169.254 -j REJECT
ip6tables -I OUTPUT -m owner --uid-owner "$builder_uid" -d fd20:ce::254 -j REJECT

# Activates environment $1 as the builder, then roots what it built.
build_env() {
  local d=$1 n l t rooted=0
  n=$(basename "$d")
  systemd-run --quiet --wait --pipe --collect \
    --unit="devbox-image-env-$n" --uid="$builder" --gid="$builder" \
    --working-directory="$builder_home" \
    -p NoNewPrivileges=yes -p PrivateTmp=yes -p ProtectSystem=full \
    -p RuntimeMaxSec=45min \
    flox -q activate --no-start-services -d "$d" -- true </dev/null || return 1
  for l in "$d".flox/run/*; do
    [ -L "$l" ] || continue
    t=$(readlink "$l")
    [[ "$t" =~ ^/nix/store/[0-9a-z]{32}-[A-Za-z0-9+._?=-]+$ ]] || continue
    nix-store --check-validity "$t" 2>/dev/null || continue
    ln -sfn "$t" "$roots/$n.$(basename "$l")"
    rooted=1
  done
  [ "$rooted" = 1 ]
}

built=() failed=()
for d in "$envs"/*/; do
  n=$(basename "$d")
  if build_env "$d"; then
    built+=("$n")
  else
    [ "$n" != devbox-base ] || { status "failed: devbox-base didn't build"; poweroff; exit 1; }
    failed+=("$n")
    echo "devbox-image: $n's environment didn't build" >&2
  fi
done

# The builder and everything it owns, outside the store, go: a hook could
# have asked for lingering (a user manager that outlives it), or left files
# anywhere it can write. Anything of its that remains fails the build.
loginctl disable-linger "$builder" 2>/dev/null || true
loginctl terminate-user "$builder" 2>/dev/null || true
pkill -KILL -u "$builder_uid" 2>/dev/null || true
userdel -r -f "$builder" 2>/dev/null || true
rm -rf "$builder_home" "/var/lib/systemd/linger/$builder"
builder_files() { find / -xdev -path /nix/store -prune -o -uid "$builder_uid" -print0 2>/dev/null; }
builder_files | xargs -0r rm -rf -- || true
iptables -D OUTPUT -m owner --uid-owner "$builder_uid" -d 169.254.169.254 -j REJECT
ip6tables -D OUTPUT -m owner --uid-owner "$builder_uid" -d fd20:ce::254 -j REJECT
if [ -n "$(builder_files | head -c1)" ]; then
  status "failed: files of the environment builder remain"
  poweroff
  exit 1
fi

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
