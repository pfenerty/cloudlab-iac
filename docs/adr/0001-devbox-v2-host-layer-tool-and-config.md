# 0001: Devbox v2: NixOS host, a Go devbox tool, one JSON config

- Status: accepted; implemented 2026-12-28 (cut-over: lab-9v1.7)
- Date: 2026-12-26
- Issue: lab-9v1.1 (epic lab-9v1)

## Context

The dev workspace (`modules/gcp/workspace`) is configured by bash.
`startup.sh.tftpl` is about 1,000 lines. It embeds roughly fifteen scripts as
heredocs and writes the deployment's data as awk-parsed files under
`/etc/devbox`. `devbox-packages.sh` runs in the image build and again on every
boot, `devbox-image-build.sh` builds the image as a throwaway VM's startup
script, and `scripts/devbox` and `scripts/devbox-image` drive it from the Mac.

The 2026-12-25 maturity review traced most of the friction to layering. Flox
is used for three jobs at once:

- the system layer: devbox-base supplies Claude Code, gh, tsh and the shell
  tools to every user;
- the project layer: each repository's own environment;
- the image store: the build preloads environments into `/nix/store`.

Credentials reach agents through PATH and environment variables, and a Flox
activation rewrites both. So `devbox-agent-env` re-exports credentials after
activation, and a gh wrapper searches PATH for the real gh. The security
invariants (no metadata server for agents or dev, agents can't read each
other's homes, dev isn't root) are checked after the fact by `devbox-check`,
not tested before a change merges.

Four questions decide the shape of v2.

## Decision

### 1. Host layer: NixOS, built from a flake

The devbox image is a NixOS system for aarch64 (the c4a spot VM), built from
a flake in this repository into a GCE image. It declares:

- users, groups and sudoers (lab-w1z's rules: dev has no root);
- the metadata firewall as nftables rules;
- the Teleport node (`services.teleport`) and one tbot unit per identity;
- rootless Docker for dev and each agent, and the rootful daemon for root;
- the idle timer and the devbox tool's units;
- the system packages.

GitHub Actions builds the image from `flake.lock`, acting as the
`devbox-image-builder` WIF identity, which can only touch `devbox-image-*`
resources (`modules/gcp/image-builder`). Nothing unpinned is downloaded: the
lock pins every input, which replaces `scripts/update-pins` for the host.

Why NixOS over Ubuntu with Packer and Ansible:

- Nix is already on the box (Flox is built on it), so this adds no new
  toolchain. Packer and Ansible would add two.
- `nixosTest` boots the configuration in VMs and asserts on it, which is the
  natural shape for lab-9v1.6's security invariants.
- A boot applies a configuration that already exists. It doesn't run an
  installer that can half-finish.

Costs we accept:

- There's no official aarch64 GCE image, so we build our own. nixpkgs'
  `google-compute-image` module supports it.
- tbot has no NixOS module, so we write a small one.
- VM tests need KVM. GitHub's hosted x86_64 runners have it for public
  repositories. The tests run the same configuration built for x86_64,
  because the invariants don't depend on the architecture. The image itself
  is built on an arm64 runner.

### 2. The devbox tool is written in Go

One Go module (`cmd/devbox`) replaces both the Mac-side scripts and the
on-box helpers:

- Mac side: up, down, status, ssh, admin, check, snapshot, tailnet, repo.
- On the box: the Octo STS exchange and git credential helper, the agent
  launcher, the idle detector, check, and repo.

Go fits because the SDKs it needs are Go (Google Cloud, Teleport, Octo STS),
a static binary drops into the Nix closure and onto a Mac with no runtime,
and it parses TOML and JSON properly where the bash uses awk. CI runs its unit
tests (lab-9v1.3).

### 3. Config contract: one JSON document in instance metadata

Terraform renders the deployment's data as one JSON document with
`jsonencode` and puts it in the instance template's metadata under the key
`devbox-config`. The data:

- project and zone, Teleport proxy, idle and uptime limits;
- each identity's user, repos, Kubernetes access, Google service account and
  credential config, GitHub policy, and tbot settings;
- dev's identity, shell and dotfiles;
- checkouts;
- Claude Code's managed settings and sandbox domains;
- the names of the Secret Manager secrets.

The document has a top-level `"version"` field. The tool refuses a major
version it doesn't know, and a schema in the Go module (with tests) defines
the contract. At boot, a oneshot unit (`devbox setup`) reads the document from
the metadata server and writes each identity's files: tbot configs,
git/gcloud/kube config, and access summaries. No other boot script runs.

The document holds **no secrets**, only names of Secret Manager secrets. Root
reads it from the metadata server, which the nftables rules close to dev,
the agents and Nix builds.

We don't bake identities into the image. If we did, every identity, repo or
policy change would mean an image rebuild, and both Terraform and the flake
would need to know the identities. With the document, the image is generic and
the same for every deployment, and Terraform stays the one place the
deployment is described. A new template picks up a changed document on the
next `devbox up`, as the startup script does today.

### 4. Layer split: system tools on the host, Flox only for repositories

Everything every user gets comes from the NixOS configuration: Claude Code
(pinned), gh, tsh and tbot, git, zsh, and the shell tools. Today these come
from devbox-base, which goes away.

Flox is used only for each repository's own environment. The image build
preloads mapped repositories' environments into the store without running
their hooks (lab-0eb.2's rule stands), so activating one downloads nothing
unless its lock changed.

Credentials reach tools through the tools' own config files at fixed paths,
not through PATH or the environment (lab-9v1.2):

- git uses its credential helper, set by absolute path in `/etc/gitconfig`;
- gcloud uses `credential_file_override` in each agent's gcloud properties;
- kubectl uses `~/.kube/config`.

So no Flox activation can redirect them.

## Consequences

- `startup.sh.tftpl`, `devbox-packages.sh`, `devbox-image-build.sh`,
  `scripts/devbox-image`, the embedded helper scripts and devbox-base are
  deleted at cut-over (lab-9v1.7). `scripts/devbox` becomes a shim or goes
  (lab-9v1.3).
- The workspace module's metadata carries only `devbox-config` and the image
  family. `scripts/check-boot-script` gives way to tests of the rendered
  document against the Go schema.
- Changing a system tool means rebuilding the image, as a devbox-base change
  does today. Updating a pin means a `nix flake update` PR, not
  `scripts/update-pins`.
- Story order follows: credentials through config files (lab-9v1.2), then the
  Go tool and contract (lab-9v1.3), the on-box helpers (lab-9v1.4), the NixOS
  image (lab-9v1.5), VM tests (lab-9v1.6) and cut-over (lab-9v1.7). Scratch
  VMs (lab-93j) build on the image.
