# GitHub: agents' PRs merge only with your approval, enforced by GitHub.
#
# Coding agents push with the cloudlab-agents GitHub App, through Octo STS
# (agent_github on module.workspace; per-identity trust policies at the end
# of this file). Its tokens can have Contents and Pull requests write, which
# also lets them merge. On each public repo it can reach, a ruleset requires a pull
# request into the default branch, approved by a code owner, and CODEOWNERS
# names only you. Apps can't be code owners, so only your personal account's
# approval counts: the App can't approve Renovate's PRs, or merge its own.
# Agents request your review when they open a PR (the devbox's gh wrapper
# adds it). A push after your approval needs approving again. Repositories
# with CI also require its checks to pass (required_checks).
#
# GitHub never lets you approve your own PR, so your PRs, and those of tokens
# that act as you (Renovate, apko-cicd's update job), merge through the admin
# bypass: the "bypass rules" box. Force pushes and deletions of the default
# branch need an admin too.
#
# Private repos can't have rulesets on GitHub Free, so the App's private repos
# are fenced only by where the App is installed: agent_app_installation
# below, the repositories some identity is granted and no others.
#
# The provider authenticates with GITHUB_TOKEN, or else `gh auth token`.
provider "github" {
  owner = "pfenerty"
}

locals {
  # Where the cloudlab-agents App is installed, per owner: "Only select
  # repositories", set by hand in GitHub (Settings > Applications > Installed
  # GitHub Apps > cloudlab-agents > Configure, and the same under each
  # organization's settings). It's exactly the repositories agent_identities'
  # github grants name (repositories and read), plus the owner's .github,
  # where Octo STS reads the trust policies through the App. An App token
  # can't reach any other repository, whatever a policy says, so dotfiles and
  # the other private repos stay out of agents' reach.
  #
  # Drift: the agent_app_installation check fails the plan when a grant names
  # a repository missing here (install the App there by hand, then add it),
  # or this lists one no grant needs (uninstall it, then remove it). Nothing
  # here can read the installation itself, so after changing it in GitHub,
  # compare its list with this one by eye.
  agent_app_installation = {
    pfenerty    = [".github", "apko-cicd", "homelab", "ocidex", "planning"]
    tektonic-ci = [".github", "cache-gcs", "core", "reporter-github"]
  }

  # The only approver that counts. Must have write access to each repo.
  agent_pr_approver = "pfenerty"

  # Every public, non-archived repo, installed or not: one added to the
  # App's installation later is guarded already. Archived repos are
  # read-only.
  agent_guarded_repos = toset([
    ".github",
    "apko-cicd",
    "auto-provider-id",
    "cloudlab-iac",
    "devbox",
    "FIPS-APKs",
    "flux-bootstrap",
    "homelab",
    "hoopstate",
    "ocidex",
    "talos-aws-gitops",
    "terraform-vault",
  ])

  # Status checks a PR into the default branch must pass, per repository in
  # agent_guarded_repos: the job names of its pull_request workflows. Only
  # GitHub Actions (app 15368) can report them, so a commit status posted by
  # anything else doesn't count.
  required_checks = {
    "cloudlab-iac" = ["checks"] # .github/workflows/checks.yml
  }
}

# Octo STS's policy repository (modules/gcp/octo-sts): who may get which
# GitHub token. Policies are owner-level files under .github/chainguard/,
# written below as you. It's in agent_guarded_repos, so changing one any
# other way takes your approval. Public, since rulesets need it on GitHub
# Free; the policies name SPIFFE IDs and repositories, nothing secret.
resource "github_repository" "policy" {
  # checkov:skip=CKV_GIT_1:Public on purpose: rulesets need it on GitHub Free, and the policies hold nothing secret
  # checkov:skip=CKV2_GIT_1:Protected by the humans-merge ruleset below, which checkov doesn't connect to the repository
  name        = ".github"
  description = "Octo STS trust policies: which Teleport-issued identities get which GitHub tokens. Managed by cloudlab-iac (github.tf)."
  visibility  = "public"
  auto_init   = true

  has_issues   = false
  has_projects = false
  has_wiki     = false
}

# CODEOWNERS: you own everything, so a code-owner review means yours. It
# lands on the default branch as you, before the ruleset (it'd need a PR
# afterwards). Left alone if someone edits it later.
resource "github_repository_file" "codeowners" {
  for_each   = local.agent_guarded_repos
  depends_on = [github_repository.policy]

  repository          = each.key
  file                = ".github/CODEOWNERS"
  content             = "# Managed by cloudlab-iac (github.tf): only this account's approval merges a PR.\n* @${local.agent_pr_approver}\n"
  commit_message      = "chore: CODEOWNERS, so PRs need ${local.agent_pr_approver}'s approval (cloudlab-iac github.tf)"
  overwrite_on_create = false

  lifecycle {
    ignore_changes = [content, commit_message, branch]
  }
}

resource "github_repository_ruleset" "humans_merge" {
  for_each   = local.agent_guarded_repos
  depends_on = [github_repository_file.codeowners]

  name        = "humans-merge"
  repository  = each.key
  target      = "branch"
  enforcement = "active"

  conditions {
    ref_name {
      include = ["~DEFAULT_BRANCH"]
      exclude = []
    }
  }

  # Repository admin (role 5): you, and tokens that act as you. Needed for
  # your own PRs (no self-approval) and direct pushes like this file's.
  bypass_actors {
    actor_id    = 5
    actor_type  = "RepositoryRole"
    bypass_mode = "always"
  }

  rules {
    deletion         = true
    non_fast_forward = true

    pull_request {
      required_approving_review_count   = 1
      require_code_owner_review         = true
      require_last_push_approval        = true
      dismiss_stale_reviews_on_push     = true
      required_review_thread_resolution = false
    }

    dynamic "required_status_checks" {
      for_each = length(lookup(local.required_checks, each.key, [])) > 0 ? [local.required_checks[each.key]] : []
      content {
        strict_required_status_checks_policy = false
        dynamic "required_check" {
          for_each = required_status_checks.value
          content {
            context        = required_check.value
            integration_id = 15368
          }
        }
      }
    }
  }
}

# Octo STS trust policies (modules/gcp/octo-sts): per agent identity and
# owner, from agent_identities' github grants. Each admits that identity's
# SPIFFE ID from Teleport's issuer, and gives its token only the listed
# repositories and permissions, whatever the App could do. Written straight to
# each owner's .github repository as you, so this file is where they change.
provider "github" {
  alias = "tektonic_ci"
  owner = "tektonic-ci"
}

locals {
  agent_github_owners = ["pfenerty", "tektonic-ci"]

  # Per identity and owner, up to two policies: <name> for the repositories
  # it may change (with its permissions), and <name>-read for those it may
  # only read. An installation token has one set of permissions for all its
  # repositories, hence two.
  agent_trust_policies = merge(flatten([
    for name, i in local.agent_identities : [
      for owner, g in try(i.github, {}) : {
        for policy, spec in {
          (name)         = { repositories = try(g.repositories, []), permissions = try(g.permissions, {}) }
          "${name}-read" = { repositories = try(g.read, []), permissions = { contents = "read" } }
          } : "${owner}/${policy}" => {
          owner  = owner
          policy = policy
          content = join("", [
            "# Managed by cloudlab-iac (github.tf): Octo STS trust policy for the\n",
            "# coding agents' identity ${name} on the dev workspace.\n",
            yamlencode({
              issuer       = "https://${local.teleport_cluster_name}/workload-identity"
              subject      = module.agent_identity.identities[name].spiffe_id
              repositories = spec.repositories
              permissions  = spec.permissions
            }),
          ])
        } if length(spec.repositories) > 0
      }
    ]
  ])...)
}

check "agent_app_installation" {
  assert {
    condition = alltrue([
      for owner in local.agent_github_owners :
      toset(lookup(local.agent_app_installation, owner, [])) == toset(concat([".github"], flatten([
        for i in values(local.agent_identities) :
        concat(try(i.github[owner].repositories, []), try(i.github[owner].read, []))
      ])))
    ])
    error_message = "agent_app_installation must list exactly the repositories agent_identities' github grants name, plus .github, per owner. Change the App's installation in GitHub to match, then this list."
  }
}

check "agent_github_owners" {
  assert {
    condition     = alltrue([for p in values(local.agent_trust_policies) : contains(local.agent_github_owners, p.owner)])
    error_message = "An agent identity grants GitHub access under an owner github.tf can't write policies for. Add a provider alias and resource for it."
  }
}

resource "github_repository_file" "agent_trust_policy" {
  for_each = { for p in values(local.agent_trust_policies) : p.policy => p if p.owner == "pfenerty" }

  repository          = github_repository.policy.name
  file                = ".github/chainguard/${each.key}.sts.yaml"
  content             = each.value.content
  commit_message      = "chore: Octo STS policy ${each.key} for the coding agents (cloudlab-iac github.tf)"
  overwrite_on_create = true
}

resource "github_repository_file" "agent_trust_policy_tektonic_ci" {
  provider = github.tektonic_ci
  for_each = { for p in values(local.agent_trust_policies) : p.policy => p if p.owner == "tektonic-ci" }

  repository          = ".github"
  file                = ".github/chainguard/${each.key}.sts.yaml"
  content             = each.value.content
  commit_message      = "chore: Octo STS policy ${each.key} for the coding agents (pfenerty/cloudlab-iac github.tf)"
  overwrite_on_create = true
}

# The devbox image workflow's settings (.github/workflows/devbox-image.yml):
# which Google identity it acts as, and what it builds. None is secret, so
# they're variables, not secrets.
data "github_repository" "cloudlab_iac" {
  full_name = "pfenerty/cloudlab-iac"
}

resource "github_actions_variable" "devbox_image" {
  for_each = {
    DEVBOX_IMAGE_WIF_PROVIDER    = module.image_builder.workload_identity_provider
    DEVBOX_IMAGE_SERVICE_ACCOUNT = module.image_builder.service_account
    DEVBOX_IMAGE_CONFIG          = jsonencode(local.devbox_image_config)
  }

  repository    = data.github_repository.cloudlab_iac.name
  variable_name = each.key
  value         = each.value
}
