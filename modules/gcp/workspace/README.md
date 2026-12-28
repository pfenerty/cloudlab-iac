# modules / gcp / workspace

The cloud dev workspace: a spot Arm VM that exists only while it's used,
reached only through Teleport ([`modules/gcp/teleport`](../teleport)), with a
persistent data disk for everything worth keeping.

## How it's used

```sh
scripts/devbox up        # create the VM (about 70 s, devbox check included)
scripts/devbox up --repo pfenerty/ocidex   # ...then get that repo ready (below)
scripts/devbox repo pfenerty/ocidex        # the same on a running box
scripts/devbox ssh       # tsh ssh dev@devbox
scripts/devbox down      # delete it now; the data disk stays
scripts/devbox status
scripts/devbox snapshot  # on-demand snapshot of the data disk
scripts/devbox tailnet   # the Rex server's tailnet status, or its sign-in link
```

Run these inside the repo's Flox env (`flox activate`), which provides `tsh`.
`scripts/devbox` builds and runs the Go devbox tool (`cmd/devbox`, ADR 0001)
from the checkout, so it needs Go; a release binary (`devbox-v*` tags) on
PATH works the same without it. It talks to Compute Engine as your gcloud
login, and to the box through tsh.

`devbox config show` prints the template's `devbox-config`: the one JSON
document ([`config.tf`](config.tf)) that tells the devbox tool everything about
this deployment, in the template's metadata. Its schema is the tool's
(`internal/config`); `scripts/check-devbox-config` keeps them in step. The VM
doesn't read it yet: the on-box helpers move to it in lab-9v1.4.

The VM powers itself off after `idle_minutes` (default 30) of idleness, and
the next `devbox up` replaces it with a fresh VM from the current template.
A spot preemption does the same. To hold it up through a long unattended job,
`touch ~/.devbox-keepalive` (honoured for 4 hours). A hard cap of
`max_uptime_hours` (default 12) catches a forgotten keepalive.

## What it builds

| Piece | Why |
|-------|-----|
| A VPC network and subnet | Isolation. Nothing peers with it |
| One firewall rule: SSH from the IAP range | Break-glass only. Teleport sessions ride the VM's outbound tunnel and need no rule |
| An instance template: `c4a-standard-8` (8 Axion Arm vCPUs, 32 GB), Spot, Ubuntu 24.04 arm64, Shielded VM, OS Login | What `devbox up` creates the VM from. The VM itself is not in Terraform state |
| A 200 GB Hyperdisk Balanced data disk, daily snapshots kept 7 days | `/home`, Docker's data root, the Teleport node identity. `prevent_destroy` |
| A service account | The identity the Teleport GCP join token admits. Logging and monitoring only |

## Getting a repository ready

`devbox repo OWNER/REPO` (or `devbox up --repo`) runs `devbox-repo` on the box
over `tsh ssh -A`. For any repository the workspace maps
(`/etc/devbox/checkouts`: `checkouts`, plus each identity's repos) it clones
yours at its mapped path, along with what its Flox environment includes by
path (`../common`), through your forwarded agent, so private repositories
work. It then builds the environment, and, if an identity has the
repository among its repos, gives that identity its own clone and
environment through `devbox-agent -C` and the GitHub App. Existing clones are
left alone. An unmapped repository is refused. Cloning happens after boot,
not during it: the box holds no GitHub credential of yours.

## What persists

| Persists (data disk) | Rebuilt with every VM |
|---|---|
| `/home` (repos, `~/.claude`, gh/git config, dotfiles) | The OS and its packages (from the devbox image) |
| Docker images, volumes, build cache (`~/.local/share/docker` for dev and agents; `/data/docker` for devbox-admin's rootful daemon) | `/nix`: the Nix store (from the devbox image) |
| The Teleport node's identity (`/data/teleport`) | Anything outside `/home` you changed by hand |

`/nix` can't persist: Flox's installer refuses an existing store, and its
cleanup then empties `/nix`. The devbox image pre-loads it instead.

## The image

VMs boot from the newest image in the `devbox` family: stock Ubuntu with
Docker, Teleport and tbot, Flox, gh and zsh installed, and a Nix store holding
devbox-base and every mapped repository's Flox environment (the template's
`checkouts`, plus each identity's repos). Entering a repo's environment
downloads nothing, unless its lock changed since the image was built.

```sh
scripts/devbox-image build   # build one now (from the Mac, gcloud logged in)
scripts/devbox-image list    # the family, newest first; the newest 3 are kept
```

[`devbox-packages.sh`](devbox-packages.sh) lists the system packages. The
image build runs it, and so does every boot, which then installs only what the
image lacks: on stock Ubuntu, everything. `devbox check` warns when a boot had
to install anything (no image, or one older than the template, such as after a
Teleport upgrade).

GitHub Actions builds the image (`.github/workflows/devbox-image.yml`) when
devbox-base, `devbox-packages.sh` or the build scripts change on main, every
Monday (Ubuntu's updates, and the repositories' locks), and on demand. It
acts in Google Cloud as `devbox-image-builder`, through Workload Identity
Federation, trusted only for that workflow on main
([`../image-builder`](../image-builder)), and can touch only instances, disks
and images named `devbox-image-*`. The build VM has no service account.
Actions reads only public repositories' locks; a build from the Mac also
reads the private ones gh can.

A repository's environment comes from its default branch, and activating it
runs its hooks, so the build doesn't activate them as root. Each one
activates as `devbox-image-env`, a throwaway unprivileged user cut off from
the metadata server, in a transient systemd unit with no privilege gain, a
read-only `/usr` and `/etc` and a private `/tmp`, killed whole when
activation ends. The user, its home, its copies of the environments and
every file it owns are then deleted; a file of its that remains fails the
build. What stays is the store: root roots the packages in
`/nix/var/nix/gcroots/devbox-image`, taking only the environments'
`.flox/run` links that name a valid store path.

### The NixOS image (being built up: lab-9v1.5)

Its successor ([ADR 0001](../../../docs/adr/0001-devbox-v2-host-layer-tool-and-config.md))
is a NixOS image built from the repository's flake: the same workflow builds
it for pull requests as throwaway test images, and publishes it from main to
the `devbox-nixos` family (`.github/workflows/devbox-nixos.yml`, as the same
builder). It sets itself up from `devbox-config` at boot, with no boot
script: `nixos_image = true` (with `image` set to that family) drops the
template's `startup-script`. Nothing boots it yet; the workspace switches
over in lab-9v1.7.

## Idle cost

What the lab costs a month with the devbox off (it powers itself off when
idle and stays stopped until the next `devbox up`). us-central1 list prices
from Google's billing catalog, 2026-12-26. Hyperdisk Balanced: $0.08/GiB-mo
capacity, and each disk's first 3,000 IOPS and 140 MiB/s are free, with more
at $0.005 per IOPS and $0.04 per MiB/s a month.

| Item | Before (2026-12-25) | After |
|---|---|---|
| Data disk, 200 GiB capacity | $16.00 | $16.00 |
| Data disk, provisioned 4,200 IOPS / 440 MiB/s (free: 3,000 / 140) | $18.00 | $0 (`disk_iops`, `disk_throughput`) |
| Stopped devbox's boot disk, 30 GiB (3,180 IOPS / 185 MiB/s before) | $5.10 | $2.40 |
| Data disk snapshots (daily, 7 kept: about 10 GiB, incremental) | $0.50 | $0.50 |
| Devbox images (3 kept, about 6 GiB each) | none | $0.90 |
| Teleport VM: e2-small, 20 GiB pd-balanced, its static IP | $17.85 | $17.85 |
| Octo STS (Cloud Run, scales to zero), KMS key, logging | under $0.25 | under $0.25 |
| **Total** | **about $57** | **about $38** |

Running, the devbox adds its spot c4a-standard-8 by the hour. The data disk
holds about 36 GiB, most of it Go module and build caches (`~/go`,
`~/.cache`) for you and ci-debug. Shrinking it to 100 GiB would save $8 a
month more, but Google can't shrink a disk in place: it takes a new disk and
a copy (`prevent_destroy` guards this one). The Teleport VM is already the
smallest that holds Teleport (e2-micro's 1 GiB isn't enough).

## Shrinking the data disk

A disk can grow in place, never shrink. To make it smaller, move to a new disk
under a new name (`data_disk_name`) and copy the files across. Done once
(lab-0sg, 2026-12-26: `devbox-data`, 200 GiB, to `devbox-userdata`, 100 GiB):

1. `scripts/devbox down`, and snapshot the old disk.
2. `tofu state rm module.workspace.google_compute_disk.data`: tofu forgets the
   old disk without deleting it (`prevent_destroy` would refuse a replace).
3. Set `data_disk_name` and `data_disk_size`, plan and apply: a new blank
   disk, its snapshot schedule, and a template that attaches it.
4. Before any devbox boots on it (boot would format it blank and start
   empty): a throwaway VM with no service account mounts the old disk
   read-only and the new one, formats the new one as boot would
   (`mkfs.ext4 -m 0 -L devbox-data`), and copies with `rsync -aHAXS
   --numeric-ids`.
5. `scripts/devbox up`, check, compare. Delete the old disk once you're sure;
   its snapshot and its scheduled ones stay until you delete them.

## Boot

Every VM runs [`startup.sh.tftpl`](startup.sh.tftpl) on boot. It formats the
data disk only if it's blank, mounts it, creates the `dev` user (UID 2000,
no root: see [`dev` isn't root](#dev-isnt-root)) and `devbox-admin`, then
starts the Teleport node and the idle timer *before* installing Docker and
Flox. If a later step fails, the VM is still reachable and still powers
itself off. The rootful Docker daemon, with `br_netfilter` loaded for
Talos-in-Docker dev clusters, is root's alone; dev and the agents each have a
rootless one.

## Claude Code and Rex

Claude Code comes from devbox-base, pinned, for every user, but it runs only
as an agent identity: dev's `claude` hands off to `devbox-agent` (see
[Claude doesn't run as dev](#claude-doesnt-run-as-dev)). The boot script
installs Rex for `dev`, into `~/.local` on the data disk: so once per data
disk, and skipped on every boot after. Rex is the per-user install (`--user`), and `rex server install` sets
up its service. Rex's lingering flag, which starts that service at boot, lives
on the boot disk, so the script turns it on again (`loginctl enable-linger
dev`) on every VM.

It's last in the boot script, so a failed download can't stop the Teleport
node or the idle timer. The first boot on a new data disk takes a couple of
minutes longer while they install.

## Rex from iPhone and Mac

dev's Rex server also joins your tailnet with Rex's built-in Tailscale, as the
device `devbox`, so Rex for iOS (which can't run `tsh`) reaches it. The Mac can
use either address: `ssh://devbox` through Teleport, or the tailnet. Both reach
the same server and the same sessions. Rex only lets in the Tailscale user who
owns the device.

The server runs all the time, rather than only when a connection arrives, so
the tailnet device is online as soon as the VM boots. Its tailnet login is
under `~dev`, on the data disk, but Rex keys its state by machine ID, and each
VM has a new one: a new VM would start over with no login. Since only one VM
uses the disk at a time, the server drops the previous machine's claim
(`machine-owner`) each time it starts and takes the state over, the
documented way to reclaim it. So you sign in once per data disk:
`scripts/devbox tailnet` shows the link.

Sessions over Tailscale don't pass through Teleport, so they aren't in
Teleport's session recordings. A connected Rex app alone doesn't keep the box
up; a program running in one of its panes does.

### The tailnet is a second front door

Teleport is the front door to everything else; the tailnet is a second one,
kept on purpose for Rex on iPhone. It's bounded by what it reaches and by
the tailnet's own controls:

- **It reaches `dev`, not root.** dev has no root and can't reach the VM's
  identity ([`dev` isn't root](#dev-isnt-root)), so a session that comes in
  this way holds your logins on the box, not the box. Root stays behind
  Teleport and MFA.
- **Only Rex is on the tailnet.** Rex's Tailscale runs in its own process
  (userspace), so the box has no tailnet interface or routes: agents, and
  your other programs, can't reach the tailnet or homelab through it.
- **Rex lets in only the Tailscale user who owns the device.**

What the tailnet has to hold up itself is set in the Tailscale admin
console, by hand (lab-ted). Check it after each change to the tailnet
policy:

1. **Device approval** on (Settings, Device management). A new data disk is
   a new device: approve it once, after `scripts/devbox tailnet`'s sign-in,
   then put its new address in the policy's `hosts` entry for `devbox` (step
   3) and remove the old device from Machines.
2. **Key expiry** on for `devbox` and your iPhone (the default, 180 days):
   don't disable it on either. When it lapses, sign in again with the link
   `scripts/devbox tailnet` shows.
3. **Grants.** `devbox` is your device, not tagged (Rex lets in its owner's
   user, which a tag would take away). The policy has no allow-all rule;
   every path is a grant:
   - `autogroup:member` to `autogroup:self`: your own devices, including
     `devbox` (Rex listens on 443).
   - `autogroup:member` to `autogroup:internet`: Mullvad exit nodes.
   - `autogroup:member` to homelab's tags (`tag:k8s`, `tag:k8s-operator` and
     `tag:tsidp` on 443), plus their app grants (kubectl impersonation, the
     tsidp admin UI and claims).
   - Homelab's tags to each other, and to nothing else.

   Policy `tests` hold that shape: each homelab tag is denied `devbox:443`
   (and `tag:k8s` `devbox:22`), and you are accepted on `devbox:443`, where
   `devbox` is a `hosts` entry with its tailnet address. The console refuses
   a policy edit that breaks them, so a grant that widens to your devices
   can't be saved by accident.
4. **Tailnet Lock**: off, deferred (lab-ted). With it on, every new node
   needs a signature from a signing node (your Mac), and the Kubernetes
   operator adds nodes as it creates proxies, with keys minted through its
   OAuth client that can't be signed in advance: each proxy would wait for a
   hand signature. The grants already keep homelab off `devbox`. If it's
   turned on later, Rex's devbox node needs signing once per data disk
   (`tailscale lock sign`).
5. **Configuration audit logs** (Logs, in the admin console) record who
   changed the policy and approved devices. Look there if `devbox` changes
   owner or a grant widens.

## From your Mac

The Mac side, once:

- **SSH through Teleport.** `~/.ssh/config` includes a `tsh config` block
  (`Include teleport.config`) with a `Host devbox` entry: `User dev`,
  `ForwardAgent yes`, and `tsh proxy ssh` as the proxy command. Plain `ssh
  devbox`, Zed and Rex's `ssh://devbox` all go through it, and need a current
  `tsh login --proxy=teleport.pfenerty.dev`.
- **Rex.** `rex hosts add devbox ssh://devbox`; the tailnet address
  (`https://devbox.<tailnet>.ts.net`) can sit on the same host. `rex -S devbox`
  then runs commands there, e.g. `rex -S devbox run devbox-agent -C
  ~/code/ocidex` for Claude on ocidex, as its agent identity.
- **Zed.** Connect to server, `devbox`. Zed uses the same SSH config, and
  keeps its server in `~dev/.zed_server`.
- **Ports.** `rex -S devbox forward new -L 10350:localhost:10350` for Tilt's UI
  (add `-L` per frontend port), or `ssh -L 10350:localhost:10350 devbox`.

### Your GitHub key: push and signed commits

`dev_git` sets dev's git identity and has it sign every commit and tag with
your GitHub SSH key (`gpg.format = ssh`). The private key stays on the Mac;
git on the box reaches it through a forwarded agent, and GitHub's host keys
come from its API at boot. Without the key in the agent, `git commit` fails
rather than making an unsigned commit.

1. Load the key into the Mac's agent: `ssh-add ~/.ssh/id_ed25519`. To keep it
   across logins, add `AddKeysToAgent yes` (and `UseKeychain yes` if the key
   has a passphrase) under `Host *` in `~/.ssh/config`.
2. Register the same public key on GitHub as a **signing** key, so GitHub
   shows the commits as Verified:
   `gh auth refresh -s admin:ssh_signing_key`, then
   `gh ssh-key add ~/.ssh/id_ed25519.pub --type signing --title "GLaDOS signing"`.
3. Forward the agent when you push or commit on the box:
   - In Rex: `rex -S devbox forward ssh-agent` (runs until you stop it; every
     terminal in the session uses it). Rex doesn't forward it otherwise.
   - Over SSH: `devbox ssh -A`, or plain `ssh devbox` (`ForwardAgent yes`).

Agent users get none of this: the forwarded sockets sit in dev-only
directories (`/run/user/2000` for Rex, `/tmp/teleport-*` for SSH, both 0700),
so no agent can reach your key.

## `dev` isn't root

`dev` has no sudo but to become an agent user (`devbox-agent`) and to run
`devbox-check`, isn't in the `docker` or `sudo` group, and can't reach the
metadata server. That token is the VM's Google identity, and the Teleport
node and every agent identity's bot join with it, so a `dev` that could read
it, or become root, could act as all of them. So whatever runs as `dev`
(the Rex server and its tailnet path, your dotfiles, a package's install
script) holds your logins on the box (gh, claude), not
the box and every identity on it.

### dev's Google identity

dev's gcloud, the Google SDKs and OpenTofu use a Google identity of dev's own,
`devbox-dev@`, the same way an agent identity does: a tbot as root
(`devbox-dev-tbot`, its own Teleport bot `devbox-dev`) keeps a JWT-SVID for
`spiffe://<cluster>/devbox/dev` in `/run/devbox-dev/creds`, readable by dev
alone, and `/etc/profile.d/devbox-agent-gcp.sh` points dev's login shells at
its credential configuration. Nothing long-lived is on the disk: the JWT
lasts an hour.

It can read, not change: Viewer on the project, and the state bucket's
objects. That is enough for `tofu plan` here, which runs with `-lock=false`
(dev's `TF_CLI_ARGS_plan`), since it can't write the lock. Apply from your
Mac. Viewer can't read Secret Manager values, but Terraform state holds the
secrets it knows, as it does for anyone who can plan. The root's GitHub and
Teleport providers still need their own logins (`gh`, `tsh`).

Revoke any gcloud login from before, once: as dev, `gcloud auth revoke
--all` and `gcloud auth application-default revoke`. `devbox-check` fails if
dev's token isn't for `devbox-dev@`.

Root is the `devbox-admin` login, reached only through Teleport's
`devbox-admin` role, which requires per-session MFA (`teleport/`):

```sh
scripts/devbox admin            # tsh ssh devbox-admin@devbox, then sudo -i
```

Use it for what needs root: privileged containers on the rootful daemon
(`sudo docker ...`), the system journal, `/data/teleport`. Its home is on the
boot disk and goes with the VM. Your images and volumes from before dev went
rootless are still in `/data/docker`, the rootful daemon's; remove them from
there once you don't need them (`sudo docker system prune -a`).

The boot script, which runs as root, writes nothing into a home itself: what
goes there (`~/.zshenv`, `~/.kube`, Rex's drop-in) is written as the home's
owner, so a symlink in a home can't turn root's write against the system.

## Agents run as agent identities, not `dev`

Coding agents get Linux users of their own, one per agent identity
(`agent_identities`): `agent-<name>`, all in the `agents` group. So they can't
read or use anything you log in to on the box (gh, gcloud, claude, tsh, the
forwarded ssh-agent), and one identity can't use another's credentials.

| | `dev` (you) | `agent-<name>` |
|---|---|---|
| UID | 2000 | the identity's `uid` (2001-2099; group `agents` is 2100) |
| sudo | only as an agent user (`devbox-agent`), and `devbox-check` | no |
| Docker | its own rootless daemon: no privileged containers | its own rootless daemon: no privileged containers |
| Other users' homes | agents' through `devbox-agent`; else no | no (`/home/*` are 0750) |
| GCE metadata server (the VM's Google identity) | no: refused by a firewall rule for UID 2000 | no: refused by a firewall rule for the `agents` group |
| Teleport node identity (`/data/teleport`) | no (root only) | no (root only) |
| dev's Rex server | yes | no (its socket is dev's alone) |

Each identity gets everything below on its own: its Teleport bot and tbot,
its Google service account, its kubeconfig, its Docker daemon, its Claude Code
and its clones. Adding one is an entry in `agent_identities` (a name, a UID
that no identity has used, and optionally Kubernetes groups), then applying
this root and the Teleport root, and `devbox down && devbox up`.

Before identities there was a single user, `agent`, with UID 2001. The
identity given UID 2001 takes over its home on the next boot
(`/home/agent` becomes `/home/agent-<name>`).

### Claude doesn't run as dev

Claude Code on the box runs as an agent identity, never as you: a session as
`dev` would hold your git identity and your gh, gcloud and tsh logins, and
everything it pushed would be yours. So dev's `claude` is a wrapper, first on
dev's PATH ([`devbox-dev-claude.sh`](devbox-dev-claude.sh)): in a checkout it
runs `devbox-agent -C` on that checkout, Claude as the repo's identity in its
own clone; elsewhere it refuses and says how. Pass `--as NAME` through
`devbox-agent` for another identity. Arguments go to Claude.

It's a guardrail, not a wall: the real binary still runs by its path. If it
does, the SessionStart hook in Claude Code's managed settings
(`/etc/claude-code/managed-settings.json`, from
[`claude-session-context.sh`](claude-session-context.sh)) warns you and tells
Claude that the session holds your identities. dev needs no Claude login on
the box; agents use theirs from Secret Manager. Remove an old one once, as
dev: `rm ~/.claude/.credentials.json`.

### What agents are told about their access

As an agent user, the same hook gives Claude its identity's access summary:
`/etc/devbox/agent-access/<name>.md`, which the boot script renders from
`agent_identities` ([`agent-access.md.tftpl`](agent-access.md.tftpl)). It
names the kubeconfig and each cluster's groups with what they may do
(`agent_kubernetes_groups`), the repositories the identity may change and
those it may only read, its Google service account, and how its PRs get
merged. It tells Claude to check Kubernetes with `kubectl auth can-i --list`,
to treat Forbidden as by design, and to say so rather than work around
missing access. Agents can re-read the file after a context reset. Because
the summary comes from the same data that grants the access, adding an
identity or a group updates it; a group's description is the one thing to
keep in step with the cluster's RBAC by hand.

### Daily flow

1. On the Mac: `scripts/devbox up`, then open a Rex pane on the box. That
   shell is `dev`: you.
2. Start an agent on a repo you have checked out:

   ```sh
   devbox-agent -C ~/code/ocidex                 # Claude Code on ocidex, as its identity (ci-debug)
   devbox-agent -C ~/code/homelab                # on homelab, as homelab
   devbox-agent --as ci-debug -C ~/code/homelab  # another identity, on purpose
   devbox-agent -C ~/code/ocidex bash            # a shell instead of Claude
   devbox-agent --list                           # the identities and their repos
   ```

3. Review what it pushes: branches and PRs from the GitHub App's bot. You
   merge.

Which identity runs: `--as NAME` if given. Otherwise `-C` takes the identity
whose `repos` include the checkout's origin (`OWNER/REPO`), and refuses a
repo that's no identity's, listing them, so a session never lands on an
identity by accident. Without `-C` (a plain shell or command), it's
`agent_default_identity`. The identities and their repos are in
`/etc/devbox/agent-identities` and `/etc/devbox/agent-repos`. Each identity
keeps its own clones, in its own home: the same repo checked out by two
identities is two clones.

`devbox-agent -C DIR` gives the agent user its own clone of your checkout at
the same path under its home (`~/code/ocidex` →
`/home/agent-<name>/code/ocidex`), from the same remote, through the GitHub
App. It clones the checkouts the repo's Flox environment includes by path too
(`{ dir = "../common" }`), so the include resolves, then runs Claude Code
inside `flox activate`: every tool the repo declares is on the agent's PATH.
Tools belong in the repos' Flox environments, never in this boot script.
Clones that exist are only fetched, so the agent's branches and uncommitted
work survive between sessions. Only your checkouts' paths and remotes cross
over, never their files: a shared checkout would let an agent plant hooks
that later run as you, with your key. The App has to be installed on every
repo involved, includes included (`common` is pfenerty/planning). It's
installed on all repositories, so each identity's reach is its trust policy
alone (`github.tf` says how to narrow the installation). An include
that isn't a git checkout on your side is skipped with a warning. Flox still
activates, because `manifest.lock` holds each include's manifest, but the
hooks below lose common's dispatcher.

Agent users' global git hooks match yours: `~/.config/git/hooks` stubs that
hand off to `~/code/common/bin/git-hook-dispatch` (bd-sync, then the repo's
`.beads/hooks`, such as homelab's secret guard).

Other forms:

```sh
devbox-agent [--as NAME]           # a login shell as an agent user, in its home
devbox-agent [--as NAME] CMD...    # CMD as an agent user, in its home
```

`devbox-agent` is `sudo -u agent-<name>` with a fresh environment: nothing of
yours carries over but the terminal settings. Agent homes are on the data
disk, and the boot script installs Claude Code for each there. The scripts
are [`devbox-agent.sh`](devbox-agent.sh) (yours) and
[`devbox-agent-workspace.sh`](devbox-agent-workspace.sh) (the agent's half).

The metadata block matters: that token is the VM's own identity, the one
Teleport trusts to join the node and every agent bot. It's a systemd unit
(`devbox-agent-firewall`), ordered before the agent users' services, so it's
in place on every boot.

### An agent identity's own identities

| Service | identity `<name>` is | How |
|---|---|---|
| Teleport | bot `devbox-agent-<name>` | Its own tbot (root, `devbox-agent-<name>-tbot`) joins with the VM's GCP identity. Its role can only fetch its workload identity, plus its Kubernetes roles: no logins or nodes |
| Google Cloud | `devbox-agent-<name>@` | tbot keeps a JWT-SVID (`spiffe://teleport.pfenerty.dev/devbox/agent/<name>`) in `/run/devbox-agent-<name>/creds`, readable by `agent-<name>` alone. gcloud exchanges it through workload identity federation (`modules/gcp/agent-identity`) |
| GitHub | the GitHub App's bot (`APP-SLUG[bot]`), limited to the identity's trust policy | 1-hour installation tokens from Octo STS for its JWT-SVID. See [GitHub for agents](#github-for-agents) |
| Kubernetes | `agent_kubernetes_base` (every identity: `teleport:devagent` on homelab) plus the identity's own `kubernetes` groups | tbot keeps a kubeconfig in `/run/devbox-agent-<name>/kube`, readable by `agent-<name>` alone; `~/.kube/config` links to it. See [Kubernetes for agents](#kubernetes-for-agents) |
| Anthropic | you (default), or the Console's `agents` workspace | See below |

As an agent user, every tool finds its credentials in its own config file,
not in PATH or the environment, so a repo's Flox environment can't redirect
them (lab-9v1.2): git's credential helper is set by absolute path in
`/etc/gitconfig`, gcloud's `credential_file_override` and project are in
`~/.config/gcloud/configurations/config_default`, the Google SDKs find the
credential configuration as Application Default Credentials
(`~/.config/gcloud/application_default_credentials.json`, a link), and
kubectl uses `~/.kube/config`. Boot writes them. `devbox-agent`, after
activating a repo's environment, unsets any variable that would override
them (`devbox-agent-env`, which also puts the gh wrapper back first on PATH:
gh takes its token only from `GH_TOKEN`). Nothing long-lived is on the box: the
JWT lasts an hour, and tbot renews it. Each tbot's own identity, in
`/var/lib/devbox-agent-<name>-tbot`, is root's alone. Separate bots keep the
identities apart in Teleport too: each holds only its own roles, and the
audit log names it.

### Claude Code for agents

`agent_claude_auth` picks how agent users' Claude Code authenticates. Either
way the credential is in Secret Manager, readable only as the agent
identities' service accounts (`devbox-agent-secret NAME`), and never in your
home or Terraform state.

| `agent_claude_auth` | Credential | Usage |
|---|---|---|
| `subscription` (default) | A `claude setup-token` token, in `agent-claude-oauth-token`. Agent users' login shells export it as `CLAUDE_CODE_OAUTH_TOKEN`, cached for an hour in each one's `/run/user/<uid>` | Counts against your plan's limits, and is yours at Anthropic |
| `api_key` | The Console `agents` workspace's API key, in `agent-anthropic-api-key`, through Claude Code's `apiKeyHelper` | Billed and logged in that workspace, apart from you; needs API credits |

Add or rotate a value from your own terminal:

```sh
claude setup-token        # on the Mac; copy the token it prints
pbpaste | gcloud secrets versions add agent-claude-oauth-token --project pfenerty-cloudlab --data-file=-
pbpaste | gcloud secrets versions add agent-anthropic-api-key --project pfenerty-cloudlab --data-file=-
```

A new subscription token reaches new agent shells within an hour (or at once
on a new VM). A new API key reaches Claude Code within 5 minutes.

Only the credential `agent_claude_auth` picks is readable by the identities
(the root's `agent_claude_auth` local sets both). Switching modes means
adding the other secret's value first, then applying.

**Rotation.** A `claude setup-token` token is valid for a year, and every
identity shares it. Make a new one before it expires, and whenever an agent
user may have leaked it. Add it as a new version (above), then disable the
old one:

```sh
gcloud secrets versions list agent-claude-oauth-token --project pfenerty-cloudlab   # created: when the current one was made
gcloud secrets versions disable OLD --secret agent-claude-oauth-token --project pfenerty-cloudlab
```

Then revoke the old token in your Claude account settings, if it's listed
there. An API key (`api_key` mode) doesn't expire: rotate it in the Console's
agents workspace the same way when an agent user may have leaked it. That's
the reason to prefer it, since it's billed and revoked apart from you. A
separate key per identity would need a secret per identity, which this
module's `secrets` map can hold (one reader each), but the workspace reads
only one.

After changing the Teleport half, apply the Teleport root
([`teleport/`](../../../teleport)) after the main one.

#### The sandbox

Claude Code runs its Bash tool in its Linux sandbox (bubblewrap), for every
user on the box (which, in practice, means the agent users): Claude Code's managed settings
(`/etc/claude-code/managed-settings.json`, from the module's
`claude_managed_settings`) require it, and nothing in a user's or a
repository's settings can turn it off. It's an interim layer on top of the
Linux users, until scratch VMs are the boundary (lab-93j). It's not a
security boundary in its own right.

- **Writes:** only in the session's working directory (an agent's clone),
  `$TMPDIR`, and `~/.cache`, `~/.npm`, `~/go`, `~/.cargo`. Elsewhere, a
  write fails with `Read-only file system`.
- **Network:** through Claude Code's proxy only. The hosts in
  `claude_sandbox_domains` (GitHub, Google APIs, Nix and Flox caches, the
  language registries), plus the Teleport proxy and Octo STS, need no
  prompt. Any other host asks in the session.
- **No way around it:** Claude Code won't start without the sandbox
  (`failIfUnavailable`), and won't retry a command outside it
  (`allowUnsandboxedCommands: false`).
- **Unix sockets are refused.** Agents need none: they push over HTTPS with
  App tokens. A test that needs Docker's socket (testcontainers) fails
  inside it.
- **`docker` runs outside it.** That's the user's own rootless daemon,
  which can do nothing the user can't.

`devbox check` reports whether the managed settings require the sandbox, and
whether bubblewrap starts for each agent user. Ubuntu lets a program create
user namespaces only if an AppArmor profile allows it, so the boot script
installs one for bubblewrap (`/etc/apparmor.d/devbox-bwrap`). rootlesskit
already has one.

### GitHub for agents

Teleport's GitHub integration needs GitHub Enterprise Cloud, so agents get
GitHub tokens from Octo STS instead (`agent_github`,
[`modules/gcp/octo-sts`](../octo-sts)). Nothing on the VM holds a GitHub key
or token that outlives an hour:

- Each identity's tbot keeps a second JWT-SVID, with Octo STS's domain as
  audience, in `/run/devbox-agent-<name>/github` (that user alone).
- `devbox-github-token [OWNER[/REPO]]` (agent users' PATH) presents it to
  Octo STS with scope OWNER and a policy name. Octo STS reads the trust
  policy `OWNER/.github/.github/chainguard/<policy>.sts.yaml`, checks the
  JWT's issuer and subject (the identity's SPIFFE ID) against it, and
  returns a 1-hour token of the cloudlab-agents App limited to the policy's
  repositories and permissions. Cached for 50 minutes in `/run/user/<uid>`.
- Each identity has up to two policies per owner, from its `github` grants
  in the root's `agent_identities` (written by `github.tf`): `<name>`, for
  the repos it may change, with their permissions; and `<name>-read`,
  Contents read on the repos it may only read, such as `planning`, which
  Flox environments include. One token has one set of permissions, hence
  two. `/etc/devbox/agent-github-policies` says which covers each repo;
  anything else asks for `<name>`. A grant the App itself lacks fails at the
  exchange, so the App's permissions are the ceiling.
- Agent users' git uses it through a credential helper, by the repo's
  OWNER/REPO. The helper is in `/etc/gitconfig` and answers only agent users
  (dev's git falls through to dev's own helpers). `git@github.com:` remotes
  are rewritten to HTTPS.
- Their `gh` is a wrapper that does the same for the checkout's `origin`, or
  `default_owner` outside one. Commands that name another owner's repo
  (`gh -R other/repo`) get the wrong owner's token.
- A repo outside the identity's policy fails with Octo STS's refusal, from
  `devbox-github-token`.

dev's own `gh` and forwarded ssh-agent are unaffected.

The App can push branches and open PRs, but its PRs merge only with your
approval. The root's `github.tf` adds a `CODEOWNERS` naming only you
(`agent_github.reviewer`) and a `humans-merge` ruleset on each public repo
it can reach, the policy repo included: PRs into the default branch need a
code-owner approval, given again after any later push. Apps can't be code
owners, so the App can't approve anything. Agents' `gh pr create` requests
your review unless it names a reviewer, `gh pr merge` is refused, and their
Claude is told the same at session start. Your own PRs (and Renovate's,
whose token is yours) merge through the admin bypass, since GitHub doesn't
let you approve your own. Private repos can't have rulesets on GitHub Free:
an identity granted one could push to its default branch, so grant private
repos sparingly.

Agents' commits are authored as the App's bot (`APP-SLUG[bot]`,
`ID+APP-SLUG[bot]@users.noreply.github.com`), its ID looked up at boot from
GitHub's public API.

### Docker for agents

Each agent user has its own Docker daemon, rootless: Ubuntu's dockerd under
rootlesskit, run by that user's systemd manager
(`devbox-agent-docker.service`, which runs only for the `agents` group), with
containers in that user's namespace. Agent shells set
`DOCKER_HOST=unix:///run/user/<uid>/docker.sock`, so `docker`,
`docker compose`, `docker buildx` and testcontainers just work. Images and
volumes live in `~/.local/share/docker`, on the data disk.

It can't reach yours or another identity's, and they can't reach it. Its
containers get the network through slirp4netns, a process of the agent
user's, so the metadata-server block covers them, and they can't reach
services on the box's loopback. Privileged containers (Talos-in-Docker,
`make dev-up`) don't work rootless: run those as `devbox-admin`, or on a
scratch VM. Logs: as the user, `journalctl --user -u devbox-agent-docker`, or
as `devbox-admin`, `sudo journalctl _UID=<uid> -u devbox-agent-docker`. dev's
daemon is the same unit, run by dev's manager.

`dockerd-rootless.sh` is Docker's own launcher, vendored from the release
matching Ubuntu's `docker.io` (which ships dockerd but not the launcher).

### Kubernetes for agents

An identity's `kubernetes` maps Teleport kube clusters to the Kubernetes
groups it acts as there, e.g. `{ homelab = ["teleport:homelab-operator"] }`,
on top of `agent_kubernetes_base`, the groups every identity gets. Each
cluster gets a role on the identity's bot (`devbox-agent-<name>-kube-<cluster>`)
matching its kube agent's label `cluster=<cluster>`, and the identity's tbot
writes one kubeconfig for all of them, with certificates it renews. No login
step, nothing long-lived, and the cluster's own RBAC decides what the groups
can do.

On homelab (pfenerty/homelab, `apps/teleport-agent` and `apps/devagent-debug`):

- `teleport:devagent`, every identity: reads the whole cluster except
  Secrets (the built-in `view` role plus cluster-scoped objects and CRD
  groups), with no exec or port-forward. It may write only in
  `devagent-debug`, a sandbox namespace the agents share: pods, Jobs,
  Deployments, ClusterIP Services, Secrets and ConfigMaps, exec and
  port-forward. Pod Security restricted, no service-account token, a small
  quota, and egress to cluster pods and the internet but not the nodes or the
  LAN.
- `teleport:homelab-operator`, the homelab identity: Flux reconcile, rollout
  restart and scale, delete pods and Jobs, held to those by an admission
  policy.

Neither can create PipelineRuns or touch the CI namespaces' service accounts.
Agents re-run pipelines through Pipelines-as-Code: a fix pushed to the PR, or
a `/retest` comment, both as the GitHub App, so only what the repository
defines runs.

kubectl and tkn come from the repo's Flox environment (`devbox-agent -C`),
not the image. After changing an identity's `kubernetes`, apply the main root,
then the Teleport root ([`teleport/`](../../../teleport)) for the roles, then
`devbox down && devbox up` for the new tbot config.

The clusters themselves join through the Teleport root's `kube.tf`.

## Joining Teleport

The node uses the GCP join method. It presents its Google-signed identity
token, and the proxy admits it if the token names this project, this zone and
this service account. Nothing secret is stored on the VM. The token (and every
other Teleport resource this module names) is created by the Teleport root,
[`teleport/`](../../../teleport), from this module's `teleport` output.

The node is labelled `env=dev`, `kind=persistent`. The Teleport `access` role
needs the `dev` login (`tctl users update <you> --set-logins=<you>,dev`).

## Idle detection

Busy means any of: a Teleport session (a `teleport exec` process), a program
other than a shell in the foreground of any terminal (a Rex pane, Teleport or
SSH; a shell at its prompt doesn't count, nor does a Rex app that's merely
attached), a `claude`
process that used CPU since the last 5-minute check, a 5-minute load average
above 0.3, or a fresh keepalive file. `who` isn't used: Teleport doesn't record
sessions in utmp. Logs: `journalctl -t devbox-idle` (each check logs why it was busy, or its idle count).

## Cost (approximate)

At rest: the 200 GB data disk (~$12/month) and its snapshots. Running: the
spot VM plus an ephemeral IPv4 address, roughly $0.10–0.15/h. About $25/month
for ~90 hours.

## Changing it

A change to the template creates a new one. A running VM keeps its old
template until the next `devbox up` replaces it: `devbox down && devbox up`
picks up a change now.
