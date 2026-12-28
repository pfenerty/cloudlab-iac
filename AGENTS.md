# Agent instructions: cloudlab-iac

Infrastructure as code for a cloud lab (formerly talos-aws-terraform), moving
from AWS to Google Cloud: Teleport and the dev workspace first, clusters later.
Reusable OpenTofu modules under `modules/`, and the **live environment** at
the repository root. README.md gives the overview. Each module's README
explains its design: `modules/talos-cluster/README.md` covers clusters
(bootstrap order, machine config size, identity, cost). CONTRIBUTING.md sets
the conventions. Read them before changing modules.

## Workspace

This repo is part of `~/code/infra`. See `~/code/infra/CLAUDE.md` for the
other repos and how changes propagate between them.

- **talos-aws-gitops** (`pfenerty/talos-aws-gitops`) is the Flux repository
  clusters sync. `modules/bootstrap` publishes the Secrets and ConfigMaps
  it reads (`cilium-config`, `karpenter-config`, `cluster-versions`, …). A
  change to their names or shapes lands here first, then in talos-aws-gitops.

## The live environment

`main.tf`, `variables.tf`, `outputs.tf` and `versions.tf` at the root are what
actually runs in the account. They only call modules. State is in Cloud Storage (`pfenerty-cloudlab-tfstate`), through
a gitignored `backend.hcl`, and account-specific secrets go in a gitignored
`terraform.tfvars`. Never commit either: the repo is public. Plan before every
apply and show the plan. Applies change real infrastructure.

## Layout

| Path | What |
|------|------|
| `main.tf` (root) | The live lab, on Google Cloud: `module.teleport` and `module.workspace` |
| `modules/talos-cluster` | Convenience wrapper: one cluster plus its bootstrap in one apply |
| `modules/cluster` | VPC, LB, ASGs, Talos machine config + bootstrap (`aws`, `talos`, `local`) |
| `modules/bootstrap` | Cilium, health gate, Flux, OIDC/IRSA, Karpenter AWS side (`kubernetes`, `helm`, `flux`) |
| `modules/network` | VPC and public subnets; called by `modules/cluster` unless it is given `network` |
| `modules/runner` | Fargate OpenTofu runner for `private_api` clusters, its image (`image/`), and the state bucket |
| `modules/teleport` | Standalone self-hosted Teleport server (AWS) |
| `modules/gcp/teleport` | The same on Google Cloud. `modules/gcp/` holds the GCP side of the migration |
| `modules/gcp/workspace` | The cloud dev workspace (template, data disk, Teleport GCP join) |
| `modules/gcp/image-builder` | Who builds the devbox image: GitHub Actions through WIF, limited to `devbox-image-*` images |
| `flake.nix`, `nix/` | The devbox host (ADR 0001): NixOS, built into an arm64 GCE image. `nix/system.nix` is the box, `nix/host.nix` the image, `nix/tests/invariants.nix` its security tests |
| `cmd/devbox`, `internal/` | The devbox tool (Go, ADR 0001): the workspace's Mac side (`internal/cli`: up, repo, down, status, ssh, admin, check, snapshot, tailnet, config) and its on-box helpers (`internal/box`: one multi-call binary, linked as devbox-agent, devbox-check, ...; deployed by the NixOS image). `internal/config` is the devbox-config contract's schema |
| `scripts/devbox` | Shim: builds `cmd/devbox` from the checkout and runs it |
| `scripts/check-devbox-config` | Renders the workspace's devbox-config with sample inputs and validates it strictly against `internal/config` (CI) |
| `scripts/devbox-nixos-image` | Boots a throwaway VM from a test image (or main's), with the live template's devbox-config; also what CI publishes images with (`.github/workflows/devbox-nixos.yml`) |
| `scripts/devbox-nixos-envs`, `scripts/devbox-nixos-build-inputs` | What the image carries beyond its system: the mapped repositories' Flox environments, and what its boot rebuild would otherwise download (CI) |
| `scripts/remote.sh` | Laptop side of the runner: upload, run-task, follow logs, ECS Exec shell |
| `examples/` | Each module on its own, with local, gitignored state and tfvars |
| `docs/hardening.md` | STIG/CIS accounting |
| `docs/adr/` | Architecture decisions (0001: devbox v2, NixOS host, Go tool, JSON config) |

## Quality gates

`flox activate` provides `tofu`, `talosctl`, `awscli2` and `kubescape`, plus
`bd` from `~/code/common`. tflint, checkov, terraform-docs and shellcheck
aren't in it yet. `.github/workflows/checks.yml` runs every gate on each PR,
and the humans-merge ruleset (`github.tf`, `required_checks`) requires its
`checks` and `invariants` jobs on main. Before pushing:

```sh
tofu fmt -recursive -check
tofu init -backend=false && tofu validate   # in each module, example and root
pre-commit run --all-files   # tflint, terraform-docs, checkov (see CONTRIBUTING.md)
shellcheck --severity=warning scripts/*   # the shell ones; the Python ones must py_compile
go vet ./... && go test ./...  # the devbox tool; gofmt -l cmd internal prints nothing
scripts/check-devbox-config  # renders devbox-config, validates it against the Go schema
nix fmt -- --check nix flake.nix   # with Nix: the flake's formatting
nix build .#checks.x86_64-linux.invariants   # the VM test; needs a Linux builder with KVM (CI's invariants job)
```

The devbox-config document (`modules/gcp/workspace/config.tf`) and its schema
(`internal/config`) change together. `scripts/check-devbox-config --update`
refreshes the Go tests' copy of the render (`internal/config/testdata/
sample.json`), which the VM test boots with too. Its sample inputs are
`modules/gcp/workspace/tests/sample.tfvars`: when the config gains an input,
add a sample value there. A field that isn't additive bumps the document's
`version`.

Generated `BEGIN_TF_DOCS` tables are regenerated with terraform-docs v0.20.0
(newer versions change the table style), never edited by hand. A checkov
finding is fixed or skipped inline (`# checkov:skip=ID:reason`) on the resource.

The devbox host is NixOS (ADR 0001). Its tools, users, services and
firewall are Nix modules under `nix/`; the deployment's specifics come from
the template's devbox-config, which the box reads at boot and rebuilds itself
with (`nix/boot.nix`). `.github/workflows/devbox-nixos.yml` builds the image
on arm64 and publishes it into the `devbox-nixos` family from main (pull
requests get throwaway `devbox-nixos-test` images). A security property of
the box (who reaches the metadata server, who has root, what runs as whom)
gets a test in `nix/tests/invariants.nix`. Building the image on a Mac needs
an aarch64-linux builder.

Every download is pinned: `flake.lock` pins nixpkgs, and each `fetchurl` and
binary release (`nix/teleport.nix`, `nix/rex.nix`, `nix/gce.nix`) carries
its hash. `nix/teleport.nix`'s version follows the workspace's
`teleport_version` (Renovate bumps that one; bump the hash with it):
`scripts/check-devbox-config` fails when they differ. Don't add a
`curl | sh` or an unchecked download.

## Issue tracking

Beads (`bd`, prefix `lab`) syncs through Dolt over git (`refs/dolt/data`).
This repo is public, so its beads DB is too: don't use `bd remember`. Durable
knowledge goes in this file. Cross-repo epics live in the infra hub
(`~/code/infra/planning`, prefix `infraplan`). When an issue belongs to one,
note `Parent epic: infraplan-xyz`.

```bash
bd ready / bd show <id> / bd update <id> --claim / bd close <id>
```

Work on a branch and open a PR. Don't push to `main`.
