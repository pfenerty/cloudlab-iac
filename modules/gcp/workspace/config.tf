# The devbox config contract (docs/adr/0001): one JSON document with
# everything the devbox tool needs to know about this deployment, in the
# instance template's metadata as devbox-config. The Go tool (cmd/devbox,
# internal/config) defines its schema. Change both together: CI renders this
# with tests/boot-script.tfvars and validates it strictly against the schema
# (scripts/check-devbox-config). Additive changes keep the version; anything
# else bumps it, and the tool refuses a version it doesn't know.
#
# No secrets: only the names of Secret Manager secrets. Like the boot script,
# it depends on the module's variables alone, so CI can render it.
locals {
  devbox_config = jsonencode({
    version   = 1
    name      = var.name
    project   = var.project_id
    zone      = local.zone
    data_disk = coalesce(var.data_disk_name, "${var.name}-data")

    teleport = {
      proxy_addr      = var.teleport_proxy_addr
      version         = var.teleport_version
      node_token_name = local.join_token_name
    }
    idle = {
      minutes          = var.idle_minutes
      max_uptime_hours = var.max_uptime_hours
    }

    # The audience of the identities' Google JWTs (workload identity
    # federation).
    jwt_audience = var.agent_identity.jwt_audience

    dev = {
      shell    = var.dev_shell
      dotfiles = var.dev_dotfiles
      git      = var.dev_git
      identity = local.dev_identity == null ? null : {
        bot_name          = local.dev_identity.bot_name
        token_name        = local.dev_identity.token_name
        spiffe_path       = local.dev_identity.spiffe_path
        jwt_path          = local.dev_identity.jwt_path
        credential_config = jsondecode(var.agent_identity.dev.credential_config)
        service_account   = var.agent_identity.dev.service_account_email
      }
    }

    agents = {
      for name, a in local.agents : name => {
        user              = a.user
        uid               = a.uid
        home              = a.home
        bot_name          = a.bot_name
        token_name        = a.token_name
        run_dir           = a.run_dir
        spiffe_path       = a.spiffe_path
        jwt_path          = a.jwt_path
        credential_config = jsondecode(var.agent_identity.identities[name].credential_config)
        service_account   = var.agent_identity.identities[name].service_account_email
        repos             = a.repos
        kubernetes        = a.kubernetes
        kubeconfig        = a.kubeconfig
        github            = var.agent_identities[name].github
        github_policies   = a.github_policies
      }
    }
    agent_default           = var.agent_default_identity
    agent_shell             = var.agent_shell
    agent_shell_files       = var.agent_shell_files
    agent_kubernetes_groups = var.agent_kubernetes_groups

    checkouts = local.checkouts

    github = var.agent_github == null ? null : {
      app_slug      = var.agent_github.app_slug
      sts_url       = var.agent_github.sts_url
      sts_audience  = var.agent_github.sts_audience
      default_owner = var.agent_github.default_owner
      reviewer      = var.agent_github.reviewer
    }

    claude = {
      auth                      = var.agent_claude_auth
      managed_settings          = jsondecode(local.claude_managed_settings)
      sandbox_write             = local.claude_sandbox_write
      anthropic_api_key_secret  = var.agent_identity.anthropic_api_key_secret
      claude_oauth_token_secret = var.agent_identity.claude_oauth_token_secret
    }
  })
}
