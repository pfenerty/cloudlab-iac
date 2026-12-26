#!/bin/bash
# devbox-check [--wait]: smoke-test the workspace's auth and tools.
#
# Run as root (it re-runs itself through sudo): `scripts/devbox up` runs it
# once the box accepts sessions, and `devbox check` on the Mac runs it on
# demand. --wait first waits for the boot script to finish. For each agent
# identity it re-runs itself as that identity's user, in a login shell, so it
# sees what the agent sees, and checks:
#
#   - the metadata server is refused (the VM's own Google identity)
#   - gh goes through the wrapper and its token reaches GitHub
#   - Google: a token, and that it is the identity's own service account
#   - Kubernetes: kubectl can read pods and can't read Secrets
#   - Claude Code's sandbox (bubblewrap) starts for the user
#   - the tools resolve
#
# And for the box: the boot script succeeded, Teleport and every tbot run,
# the metadata firewall covers the agents group, Nix's build users and dev,
# dev isn't root (no root sudo, not in the docker or sudo groups), Claude
# Code's managed settings require its sandbox, and only root is a Nix
# trusted user. Prints ok / warn / FAIL per check and exits
# 1 on any FAIL. Never prints a credential.
set -uo pipefail

# Tools every session needs: flox, and devbox-base's (lab-is9), which must
# come from devbox-base (gh through the agents' wrapper, which runs it).
required_tools="flox git gh claude bd kubectl tkn flux gcloud repomix jq"
base_tools="git claude bd kubectl tkn flux gcloud repomix jq"

out() { printf '  %-5s %s\n' "$1" "$2"; }

# --- As an agent user: devbox-check --as-agent NAME ------------------------
if [ "${1:-}" = --as-agent ]; then
  name=$2
  cd /tmp || exit 1
  # Google and Kubernetes are checked as an agent's tools run them: through
  # devbox-agent-env, after an environment that set its own credential
  # variables (as a Flox activation may). They must still use the identity's.
  hostile() {
    env GOOGLE_APPLICATION_CREDENTIALS=/nonexistent CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE=/nonexistent \
      CLOUDSDK_CORE_ACCOUNT=nobody@example.invalid KUBECONFIG=/nonexistent \
      /usr/local/bin/devbox-agent-env "$@"
  }

  code=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -H 'Metadata-Flavor: Google' \
    http://169.254.169.254/computeMetadata/v1/ 2>/dev/null)
  if [ "${code:-000}" = 000 ]; then out ok "metadata server refused"
  else out FAIL "metadata server answered (HTTP $code): the VM's identity is reachable"; fi

  if [ "$(command -v gh)" = /usr/local/lib/devbox-agent/bin/gh ]; then
    if n=$(gh api installation/repositories --jq .total_count 2>/dev/null) && [ "${n:-0}" -gt 0 ]; then
      out ok "GitHub: App token through Octo STS (repositories: $n)"
    else
      out FAIL "GitHub: gh got no working token (devbox-github-token)"
    fi
  else
    out FAIL "GitHub: gh is $(command -v gh || echo missing), not the devbox wrapper"
  fi

  if ! command -v gcloud >/dev/null; then
    out warn "Google: gcloud not on PATH"
  elif tok=$(hostile gcloud auth print-access-token 2>/dev/null) && [ -n "$tok" ]; then
    email=$(curl -s -m 10 --data-urlencode "access_token=$tok" https://oauth2.googleapis.com/tokeninfo |
      jq -r '.email // empty' 2>/dev/null)
    unset tok
    case $email in
      "devbox-agent-$name@"*) out ok "Google: token for $email" ;;
      *) out FAIL "Google: token is for ${email:-an unknown account}, not devbox-agent-$name@" ;;
    esac
  else
    out FAIL "Google: gcloud got no token (workload identity federation)"
  fi

  # The credentials must come from config files, not the login's variables
  # (lab-9v1.2): the agent's tools run after a Flox activation that may set
  # its own (devbox-agent-env unsets them).
  set_vars=$(compgen -e | grep -E '^(KUBECONFIG|GOOGLE_APPLICATION_CREDENTIALS|CLOUDSDK_AUTH_[A-Z_]+)$' | tr '\n' ' ')
  if [ -z "$set_vars" ]; then out ok "credentials: from config files, none in the environment"
  else out FAIL "credentials: the login sets ${set_vars% } (profile scripts should no longer)"; fi

  if printf 'protocol=https\nhost=github.com\n\n' |
    GIT_TERMINAL_PROMPT=0 git credential fill 2>/dev/null | grep -q '^password=.'; then
    out ok "git: github.com credentials from the system helper (/etc/gitconfig)"
  else
    out FAIL "git: no github.com credentials (git config --show-origin --get-all credential.https://github.com.helper)"
  fi

  if [ ! -e "$HOME/.kube/config" ] && [ ! -L "$HOME/.kube/config" ]; then
    out ok "Kubernetes: none for this identity"
  elif ! command -v kubectl >/dev/null; then
    out FAIL "Kubernetes: kubectl not on PATH (devbox-base)"
  else
    pods=$(hostile kubectl auth can-i get pods -A 2>/dev/null)
    secrets=$(hostile kubectl auth can-i get secrets -A 2>/dev/null)
    if [ "$pods" = yes ] && [ "$secrets" = no ]; then out ok "Kubernetes: reads pods, not Secrets"
    else out FAIL "Kubernetes: can-i get pods=${pods:-error}, get secrets=${secrets:-error}"; fi
  fi

  # Claude Code's sandbox (managed settings): bubblewrap must start for this
  # user, with its own user and network namespaces, as Claude's Bash runs it.
  if ! command -v bwrap >/dev/null || ! command -v socat >/dev/null; then
    out FAIL "Claude sandbox: bubblewrap or socat missing (devbox-packages)"
  elif bwrap --ro-bind / / --dev /dev --proc /proc --unshare-all --die-with-parent true 2>/dev/null; then
    out ok "Claude sandbox: bubblewrap works for $(id -un)"
  else
    out FAIL "Claude sandbox: bubblewrap can't start for $(id -un) (AppArmor? /etc/apparmor.d/devbox-bwrap)"
  fi

  missing=""
  for t in $required_tools; do command -v "$t" >/dev/null || missing+=" $t"; done
  if [ -z "$missing" ]; then out ok "tools: $required_tools"
  else out FAIL "tools missing:$missing"; fi
  elsewhere=""
  for t in $base_tools; do
    case $(command -v "$t") in */.local/state/devbox-base/.flox/*) ;; *) elsewhere+=" $t" ;; esac
  done
  if [ -z "$elsewhere" ]; then out ok "tools come from devbox-base"
  else out FAIL "not from devbox-base:$elsewhere"; fi
  exit 0
fi

# --- As root -----------------------------------------------------------------
[ "$(id -u)" = 0 ] || exec sudo "$0" "$@"

if [ "${1:-}" = --wait ]; then
  for _ in $(seq 1 120); do
    [ "$(systemctl show -p ActiveState --value google-startup-scripts.service)" = activating ] || break
    sleep 10
  done
fi

results=$(mktemp)
trap 'rm -f "$results"' EXIT

{
  echo "box"
  state=$(systemctl show -p ActiveState --value google-startup-scripts.service)
  result=$(systemctl show -p Result --value google-startup-scripts.service)
  case "$state $result" in
    "inactive success") out ok "boot script finished" ;;
    activating*) out FAIL "boot script still running (try devbox-check --wait)" ;;
    *) out FAIL "boot script: $state, $result (journalctl -u google-startup-scripts)" ;;
  esac
  # The devbox image (scripts/devbox-image) should leave nothing to install.
  image=$(jq -r '.image // empty' /etc/devbox/image.json 2>/dev/null || true)
  if [ -s /run/devbox/boot-installs ]; then
    out warn "boot installed $(paste -sd' ' /run/devbox/boot-installs) (image ${image:-none}: missing or older than the template; scripts/devbox-image build)"
  elif [ -r /run/devbox/boot-installs ]; then
    out ok "image ${image:-unknown}: boot installed no packages"
  fi
  if systemctl is-active -q teleport; then out ok "Teleport node running"
  else out FAIL "Teleport node not running"; fi

  nixbld=$(getent group nixbld | cut -d: -f3)
  for g in agents "${nixbld:-30000}"; do
    label=$g
    [ "$g" = agents ] || label="nixbld ($g)"
    if iptables -C OUTPUT -m owner --gid-owner "$g" --suppl-groups -d 169.254.169.254 -j REJECT 2>/dev/null &&
      ip6tables -C OUTPUT -m owner --gid-owner "$g" --suppl-groups -d fd20:ce::254 -j REJECT 2>/dev/null; then
      out ok "metadata firewall covers $label"
    else
      out FAIL "metadata firewall misses $label"
    fi
  done
  if iptables -C OUTPUT -m owner --uid-owner 2000 -d 169.254.169.254 -j REJECT 2>/dev/null &&
    ip6tables -C OUTPUT -m owner --uid-owner 2000 -d fd20:ce::254 -j REJECT 2>/dev/null; then
    out ok "metadata firewall covers dev"
  else
    out FAIL "metadata firewall misses dev"
  fi
  # dev isn't root (lab-w1z): sudo as root for nothing but devbox-check, and
  # neither group that amounts to root.
  if sudo -n -l -U dev /usr/bin/true >/dev/null 2>&1; then
    out FAIL "dev may run any command as root (sudoers)"
  else
    out ok "dev has no root sudo"
  fi
  groups=" $(id -nG dev 2>/dev/null) "
  case $groups in
    *" docker "* | *" sudo "*) out FAIL "dev is in the docker or sudo group:$groups" ;;
    *) out ok "dev is in neither the docker nor the sudo group" ;;
  esac

  # Claude Code's sandbox is on for everyone, and can't be skipped or retried
  # around (managed settings; the module's claude_managed_settings).
  if jq -e '.sandbox.enabled == true and .sandbox.failIfUnavailable == true and .sandbox.allowUnsandboxedCommands == false' \
    /etc/claude-code/managed-settings.json >/dev/null 2>&1; then
    out ok "Claude sandbox on (managed settings: required, no unsandboxed retries)"
  else
    out FAIL "Claude sandbox not required by /etc/claude-code/managed-settings.json"
  fi

  # Claude doesn't run as dev: dev's claude is the hand-off to devbox-agent.
  dev_claude=$(runuser -l dev -c 'command -v claude' 2>/dev/null)
  if [ "$dev_claude" = /usr/local/lib/devbox/dev-bin/claude ]; then
    out ok "dev's claude hands off to devbox-agent"
  else
    out FAIL "dev's claude is ${dev_claude:-missing}, not the devbox-agent hand-off"
  fi

  # dev's own Google identity (agent_identity.dev): its tbot, and a token for
  # devbox-dev@ in dev's login shell, rather than a gcloud login.
  if [ -e /etc/systemd/system/devbox-dev-tbot.service ]; then
    if systemctl is-active -q devbox-dev-tbot; then out ok "dev's tbot running"
    else out FAIL "tbot devbox-dev-tbot not running"; fi
    # shellcheck disable=SC2016 # expanded by dev's shell
    email=$(runuser -l dev -c 'tok=$(gcloud auth print-access-token 2>/dev/null) &&
      curl -s -m 10 --data-urlencode "access_token=$tok" https://oauth2.googleapis.com/tokeninfo |
      jq -r ".email // empty"' 2>/dev/null)
    case $email in
      devbox-dev@*) out ok "dev's Google: token for $email" ;;
      *) out FAIL "dev's Google: token is for ${email:-nobody}, not devbox-dev@" ;;
    esac
  else
    out warn "dev has no Google identity of its own (agent_identity.dev)"
  fi

  if command -v nix >/dev/null; then
    trusted=$(nix --extra-experimental-features nix-command config show trusted-users 2>/dev/null)
    if [ "$trusted" = root ]; then out ok "Nix trusted-users: root only"
    else out FAIL "Nix trusted-users: ${trusted:-unknown}"; fi
  else
    out warn "Nix not installed (yet?)"
  fi

  while read -r name user _; do
    echo "identity $name ($user)"
    if systemctl is-active -q "devbox-agent-$name-tbot"; then out ok "tbot running"
    else out FAIL "tbot devbox-agent-$name-tbot not running"; fi
    runuser -l "$user" -c "$(printf '%q --as-agent %q' "$(readlink -f "$0")" "$name")" 2>/dev/null ||
      out FAIL "couldn't run the checks as $user"
  done </etc/devbox/agent-identities
} | tee "$results"

fails=$(grep -c '^  FAIL' "$results")
warns=$(grep -c '^  warn' "$results")
echo "devbox-check: $fails failed, $warns warnings"
[ "$fails" -eq 0 ]
