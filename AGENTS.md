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
| `modules/gcp/image-builder` | Who builds the devbox image: GitHub Actions through WIF, limited to `devbox-image-*` resources |
| `cmd/devbox`, `internal/` | The devbox tool (Go, ADR 0001): the workspace's Mac side (`internal/cli`: up, repo, down, status, ssh, admin, check, snapshot, tailnet, config) and its on-box helpers (`internal/box`: one multi-call binary, linked as devbox-agent, devbox-check, ...; deployed by the NixOS image, lab-9v1.5). `internal/config` is the devbox-config contract's schema |
| `scripts/devbox` | Shim: builds `cmd/devbox` from the checkout and runs it |
| `scripts/check-devbox-config` | Renders the workspace's devbox-config with sample inputs and validates it strictly against `internal/config` (CI) |
| `scripts/devbox-image` | Builds the devbox image (also run by `.github/workflows/devbox-image.yml`) |
| `scripts/check-boot-script` | Renders the boot script with sample inputs and shellchecks it (CI) |
| `scripts/update-pins` | Bumps the pinned Flox, Teleport apt key and Rex downloads and their checksums |
| `scripts/remote.sh` | Laptop side of the runner: upload, run-task, follow logs, ECS Exec shell |
| `examples/` | Each module on its own, with local, gitignored state and tfvars |
| `docs/hardening.md` | STIG/CIS accounting |
| `docs/adr/` | Architecture decisions (0001: devbox v2, NixOS host, Go tool, JSON config) |

## Quality gates

`flox activate` provides `tofu`, `talosctl`, `awscli2` and `kubescape`, plus
`bd` from `~/code/common`. tflint, checkov, terraform-docs and shellcheck
aren't in it yet. `.github/workflows/checks.yml` runs every gate on each PR,
and the humans-merge ruleset (`github.tf`, `required_checks`) requires its
`checks` job on main. Before pushing:

```sh
tofu fmt -recursive -check
tofu init -backend=false && tofu validate   # in each module, example and root
pre-commit run --all-files   # tflint, terraform-docs, checkov (see CONTRIBUTING.md)
shellcheck --severity=warning scripts/* modules/gcp/workspace/*.sh   # not dockerd-rootless.sh (vendored)
scripts/check-boot-script    # renders startup.sh.tftpl with sample inputs, then shellcheck
go vet ./... && go test ./...  # the devbox tool; gofmt -l cmd internal prints nothing
scripts/check-devbox-config  # renders devbox-config, validates it against the Go schema
```

The devbox-config document (`modules/gcp/workspace/config.tf`) and its schema
(`internal/config`) change together. `scripts/check-devbox-config --update`
refreshes the Go tests' copies of the render and of each identity's access
summary (the Go renderer, `internal/box/templates`, must match
`agent-access.md.tftpl` until cut-over). A field that isn't additive bumps
the document's `version`. Until cut-over (lab-9v1.7), a change to a helper
the boot template embeds lands in both its bash and `internal/box`.

Generated `BEGIN_TF_DOCS` tables are regenerated with terraform-docs v0.20.0
(newer versions change the table style), never edited by hand. A checkov
finding is fixed or skipped inline (`# checkov:skip=ID:reason`) on the resource.
`scripts/check-boot-script` needs the boot script's inputs to be the module's
variables only (`local.startup_script`), and covers the template's branches
through `modules/gcp/workspace/tests/boot-script.tfvars`: when the template
gains an input, add a sample value there.

The devbox image is built without Packer: `scripts/devbox-image` runs
`devbox-image-build.sh` as a throwaway VM's startup script and images its
disk. System packages belong in `modules/gcp/workspace/devbox-packages.sh`,
which both the image build and the boot script run, never in
`startup.sh.tftpl` directly. Changes to it or to devbox-base rebuild the image
on merge.

Nothing the boot script or image build downloads from outside Ubuntu's
archive and Flox locks is unpinned: Flox's .deb and Teleport's apt key
(`devbox-packages.sh`) and Rex's archive (`startup.sh.tftpl`) are checked
against SHA-256 values committed there, and a mismatch fails. Renovate
can't bump them (Flox publishes no checksums); `scripts/update-pins` does.
Don't add a `curl | sh` or an unchecked download.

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
