# GitHub: "humans merge", enforced by GitHub rather than by convention.
#
# Coding agents push with the cloudlab-agents GitHub App (agent_github_app on
# module.workspace). It has Contents and Pull requests write, so it could push
# to a default branch or merge its own PR. On each public repo it can reach,
# a ruleset lets only repo admins update the default branch: you, and what
# acts as you (Renovate's and apko-cicd's update tokens, which also merge
# their auto-merge PRs as you). The App can still push other branches and
# open PRs. Force pushes and deletions of the default branch need an admin
# too.
#
# Private repos can't have rulesets on GitHub Free, so the App's private repos
# (planning, infra-planning, dotfiles, ocidex-web, ...) are fenced only by
# where the App is installed. Keep that list short.
#
# The provider authenticates with GITHUB_TOKEN, or else `gh auth token`.
provider "github" {
  owner = "pfenerty"
}

locals {
  # Public, not archived, and in the App's installation (it is installed on
  # all of pfenerty's repos). Archived repos are read-only already.
  agent_guarded_repos = toset([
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
}

resource "github_repository_ruleset" "humans_merge" {
  for_each = local.agent_guarded_repos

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

  # Repository admin (role 5): you, and tokens that act as you.
  bypass_actors {
    actor_id    = 5
    actor_type  = "RepositoryRole"
    bypass_mode = "always"
  }

  rules {
    update           = true
    deletion         = true
    non_fast_forward = true
  }
}
