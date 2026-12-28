# The live cloud lab: what is actually running. Everything here is a call to a
# module under ./modules; examples/ shows each module on its own.
#
# The lab is moving from AWS to Google Cloud (2026-12). Teleport and the dev
# workspace come first. The AWS modules stay in the repository until the
# clusters move.
#
# Values that aren't secret are written inline. The rest (the ACME contact,
# the state bucket) come from gitignored terraform.tfvars and backend.hcl.

locals {
  project_id = "pfenerty-cloudlab"
  region     = "us-central1"

  # Pinned, so nothing moves zones on an unrelated change.
  zone = "us-central1-a"

  # The Teleport cluster's name. It can never change once the cluster starts:
  # it's in every certificate the cluster issues, and it's the SPIFFE trust
  # domain of every workload identity.
  teleport_cluster_name = "teleport.pfenerty.dev"

  labels = {
    environment = "cloudlab"
    managed-by  = "opentofu"
    repository  = "cloudlab-iac"
  }
}

provider "google" {
  project = local.project_id
  region  = local.region
}

# Teleport: the single front door to everything else. Clusters and the dev
# workspace dial out to it, and people reach them only through it.
module "teleport" {
  source = "./modules/gcp/teleport"

  project_id = local.project_id
  region     = local.region
  zone       = local.zone

  # DNS is on Cloudflare:
  # DNS-only (grey cloud) A records for this name and *.<name> point at the
  # teleport_public_ip output.
  domain     = local.teleport_cluster_name
  acme_email = var.acme_email
  labels     = local.labels
}

# The cloud dev workspace: a spot Arm VM created on demand by scripts/devbox,
# reached only through Teleport, with a persistent data disk.
# The devbox image: what the workspace's VMs boot from, built by a GitHub
# Actions workflow (scripts/devbox-image, .github/workflows/devbox-image.yml)
# that acts in Google Cloud only through this module's identity. The workflow
# reads its settings from the DEVBOX_IMAGE_* repository variables (github.tf).
module "image_builder" {
  source = "./modules/gcp/image-builder"

  project_id           = local.project_id
  region               = local.region
  labels               = local.labels
  github_repository    = "pfenerty/cloudlab-iac"
  github_repository_id = data.github_repository.cloudlab_iac.repo_id
}

locals {
  devbox_image_family = "devbox"
  # The NixOS image's family (.github/workflows/devbox-nixos.yml publishes
  # into it from main). Nothing boots it yet: the workspace switches with
  # nixos_image = true and image = this family (lab-9v1.7).
  devbox_nixos_image_family = "devbox-nixos"
  # scripts/devbox-image's settings, so the image matches the template.
  devbox_image_config = merge(module.workspace.image_build, {
    project = local.project_id
    zone    = local.zone
    family  = local.devbox_image_family
    keep    = 3
    labels  = local.labels
  })
}

module "workspace" {
  source = "./modules/gcp/workspace"

  project_id          = local.project_id
  region              = local.region
  zone                = local.zone
  teleport_proxy_addr = module.teleport.proxy_addr
  agent_identity      = module.agent_identity
  agent_claude_auth   = local.agent_claude_auth
  labels              = local.labels

  # The newest devbox image (scripts/devbox-image), resolved at each `devbox
  # up`: Docker, Teleport, Flox and every mapped repository's environment
  # come preinstalled. Back to "ubuntu-os-cloud/ubuntu-2404-lts-arm64" (the
  # boot script then installs it all) if the family is ever empty.
  image = "projects/${local.project_id}/global/images/family/${local.devbox_image_family}"

  # Your git on the box: commits signed with your Mac's GitHub key (GLaDOS),
  # through the agent Rex forwards. Register it on GitHub as a signing key.
  dev_git = {
    name        = "Patrick Fenerty"
    email       = "patrick@fenerty.me"
    signing_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMhE52ErCLPzPxXB/HSo8NjwR92Mm/vu52KZE0b4yHD9"
  }

  # Your shell on the box: zsh with your chezmoi dotfiles, applied at your
  # first login with a forwarded agent. Their tools come from devbox-base.
  # 100 GiB, from 200 (2026-12-26: 36 GiB used, mostly Go and build
  # caches). A new name, since a disk can't shrink; devbox-data was copied
  # across (lab-0sg).
  data_disk_name = "devbox-userdata"
  data_disk_size = 100

  dev_shell    = "/usr/bin/zsh"
  dev_dotfiles = "pfenerty/dotfiles"

  # Agents' interactive shells (devbox-agent with no command) look like
  # yours: zsh with the cosmetic part of your dotfiles, copied from your home
  # at each launch. Not your git config, hooks or atuin account.
  agent_shell = "/usr/bin/zsh"
  agent_shell_files = [
    ".zshrc", ".zsh_plugins.txt", ".antidote", ".cache/antidote",
    ".config/starship.toml", ".config/eza", ".config/bat", ".config/atuin/config.toml",
    ".config/lazygit", ".config/k9s", ".config/btop",
  ]

  # GitHub for agents: Octo STS trades each identity's Teleport JWT for a
  # token of the cloudlab-agents App, limited to the identity's trust policy
  # (github.tf). github.tf also makes the App's PRs need your approval.
  agent_github = {
    app_slug      = "cloudlab-agents"
    sts_url       = module.octo_sts.url
    sts_audience  = module.octo_sts.domain
    default_owner = "pfenerty"
    reviewer      = local.agent_pr_approver
  }

  agent_identities       = local.agent_identities
  agent_default_identity = "ci-debug"

  # Where repositories are cloned on the box, as in ~/code on the Mac, so Flox
  # includes by path resolve. Identities' default repos not listed here go to
  # code/<repo>. Adding a repository for the agents: its identity's repos (and
  # github grants) in agent_identities, and an entry here if code/<repo> is
  # the wrong place or another repo's environment includes it.
  checkouts = {
    "pfenerty/planning"           = { path = "code/common" }
    "pfenerty/cloudlab-iac"       = { path = "code/infra/cloudlab-iac" }
    "pfenerty/infra-planning"     = { path = "code/infra/planning" }
    "tektonic-ci/core"            = { path = "code/tektonic/core" }
    "tektonic-ci/cache-gcs"       = { path = "code/tektonic/cache-gcs" }
    "tektonic-ci/reporter-github" = { path = "code/tektonic/reporter-github" }
  }

  # Every identity reads all of homelab but Secrets, and may write in the
  # devagent-debug namespace, a sandbox the identities share (pfenerty/homelab:
  # apps/teleport-agent/devagent-rbac.yaml, apps/devagent-debug/).
  agent_kubernetes_base = {
    homelab = ["teleport:devagent"]
  }
  # What each group may do, for the agents' access summaries. Keep these in
  # step with homelab's RBAC (apps/teleport-agent, apps/devagent-debug).
  agent_kubernetes_groups = {
    "teleport:devagent"         = "read everything in the cluster except Secrets (all namespaces: pods and their logs, events, workloads, ConfigMaps, Flux, Tekton and Pipelines-as-Code objects, CRDs, nodes, RBAC). No exec, port-forward or writes outside devagent-debug. In the namespace devagent-debug (a sandbox shared by all agents, with no credentials in it) you may create, change and delete pods, Jobs, CronJobs, Deployments, StatefulSets, ConfigMaps, Secrets, PVCs and ClusterIP Services, and exec, attach, port-forward and kubectl debug there. Pods there must meet Pod Security restricted (runAsNonRoot, allowPrivilegeEscalation false, capabilities drop ALL, seccompProfile RuntimeDefault); a small quota applies (10 pods, 2 CPU / 4Gi requested); they reach other pods, DNS and the internet, not nodes or the LAN. Clean up what you start there. Re-running CI goes through Pipelines-as-Code (push a fix, or comment /retest on the PR), never by creating PipelineRuns."
    "teleport:homelab-operator" = "operate homelab, don't author it: flux reconcile (no suspend/resume), kubectl rollout restart and scale, delete pods and Jobs so their controllers replace them (not CloudNativePG instance pods), nothing in kube-system or teleport-agent. Real changes go through a PR to pfenerty/homelab that Flux applies."
  }
}

# The coding agents' identities. Each is its own Linux user on the workspace
# (agent-<name>), Teleport bot, Google service account, Kubernetes access
# through Teleport, and GitHub access through Octo STS: per owner, the
# repositories it may change and with what permissions, and those it may only
# read (github.tf writes those as trust policies; the App must have at least
# those permissions). repos are
# the checkouts devbox-agent -C runs as it by default. Adding one is an entry
# here, then applying this root and the Teleport root (teleport/).
locals {
  # How agents' Claude Code authenticates (modules/gcp/workspace's
  # agent_claude_auth): subscription (a claude setup-token token) or api_key.
  # Only that secret is readable by the identities.
  agent_claude_auth = "subscription"

  agent_identities = {
    # Debugs, re-runs and fixes CI. On homelab it has what every identity has
    # (agent_kubernetes_base: read all but Secrets, plus the devagent-debug
    # sandbox); re-runs go through Pipelines-as-Code. UID 2001 was the single
    # agent user's, so this identity takes over its home.
    ci-debug = {
      uid = 2001
      # devbox-agent -C on these runs as ci-debug.
      repos = [
        "pfenerty/ocidex", "pfenerty/apko-cicd",
        "tektonic-ci/core", "tektonic-ci/cache-gcs", "tektonic-ci/reporter-github",
      ]
      # Pushes fixes and opens PRs on the repos whose CI it debugs. Reads
      # pfenerty/planning (~/code/common), which their Flox environments
      # include: private, so no ruleset would guard its default branch.
      github = {
        pfenerty = {
          repositories = ["ocidex", "apko-cicd"]
          permissions  = { contents = "write", pull_requests = "write" }
          read         = ["planning"]
        }
        tektonic-ci = {
          repositories = ["core", "cache-gcs", "reporter-github"]
          permissions  = { contents = "write", pull_requests = "write" }
        }
      }
    }

    # Operates homelab and changes it through PRs that Flux applies. On the
    # cluster, homelab-operator (pfenerty/homelab, apps/teleport-agent):
    # read everything but Secrets, Flux reconcile, rollout restart and scale,
    # delete pods and jobs; an admission policy holds it to those.
    homelab = {
      uid = 2002
      kubernetes = {
        homelab = ["teleport:homelab-operator"]
      }
      repos = ["pfenerty/homelab"]
      github = {
        pfenerty = {
          repositories = ["homelab"]
          permissions  = { contents = "write", pull_requests = "write" }
          read         = ["planning"]
        }
      }
    }
  }
}

# Each agent identity's own Google Cloud identity, with no key: Teleport
# vouches for its user on the workspace (a JWT from tbot), and Google trusts
# Teleport. Grant an identity access through its service account
# (module.agent_identity.identities[NAME].service_account_member).
module "agent_identity" {
  source = "./modules/gcp/agent-identity"

  project_id            = local.project_id
  teleport_cluster_name = module.teleport.cluster_name
  identities            = keys(local.agent_identities)
  # You on the workspace (the dev user): devbox-dev@, granted below.
  dev = {}

  # Each identity runs Claude Code, so each reads the credential in use
  # (agent_claude_auth), and none the other.
  secrets = {
    agent-anthropic-api-key = {
      description = "Claude API key from the Anthropic Console's agents workspace, for Claude Code as the agent users"
      readers     = local.agent_claude_auth == "api_key" ? keys(local.agent_identities) : []
    }
    agent-claude-oauth-token = {
      description = "Claude Code token for the user's subscription (claude setup-token), for Claude Code as the agent users"
      readers     = local.agent_claude_auth == "subscription" ? keys(local.agent_identities) : []
    }
  }
}

# What you can do from the workspace, as devbox-dev@ (lab-dfq): read the
# project and this root's state, enough for `tofu plan` (with -lock=false,
# which the workspace sets for dev) and gcloud's read commands. No writes:
# apply from your Mac, so a credential taken from the box changes nothing.
# Viewer doesn't include Secret Manager values; the state does hold the
# secrets Terraform knows, as it does for anyone who can plan.
locals {
  state_bucket = "pfenerty-cloudlab-tfstate"
}

resource "google_project_iam_member" "dev_viewer" {
  # checkov:skip=CKV_GCP_117:Read-only across every service this root manages, for tofu plan; Viewer excludes secret values
  project = local.project_id
  role    = "roles/viewer"
  member  = module.agent_identity.dev.service_account_member
}

resource "google_storage_bucket_iam_member" "dev_state" {
  bucket = local.state_bucket
  role   = "roles/storage.objectViewer"
  member = module.agent_identity.dev.service_account_member
}

# GitHub tokens for Teleport-issued identities: Octo STS checks a JWT-SVID
# against a policy in the owner's .github repository (github.tf writes them)
# and returns an installation token limited to that policy.
module "octo_sts" {
  source = "./modules/gcp/octo-sts"

  project_id      = local.project_id
  region          = local.region
  allowed_issuers = ["https://${local.teleport_cluster_name}/workload-identity"]
  labels          = local.labels

  # The cloudlab-agents App. Its private key is KMS key version 1, imported
  # by hand (modules/gcp/octo-sts/README.md, Setting it up).
  github_app = { id = 6186204 }
}
