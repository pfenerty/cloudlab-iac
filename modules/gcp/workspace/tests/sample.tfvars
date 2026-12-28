# Sample inputs for rendering the devbox-config without a cloud account
# (scripts/check-devbox-config). They exercise every part of it: two
# identities, Kubernetes, GitHub, dotfiles, git signing, zsh.
project_id          = "example-project"
image               = "projects/example-project/global/images/family/devbox-nixos"
teleport_proxy_addr = "teleport.example.com:443"

agent_identities = {
  main = {
    uid        = 2001
    kubernetes = { homelab = ["teleport:devagent"] }
    repos      = ["example/app"]
    github = {
      example = {
        repositories = ["app"]
        permissions  = { contents = "write", pull_requests = "write" }
        read         = ["planning"]
      }
    }
  }
  docs = {
    uid = 2002
  }
}
agent_default_identity = "main"
agent_kubernetes_base  = { homelab = ["teleport:devagent"] }
agent_kubernetes_groups = {
  "teleport:devagent" = "read-only access to the homelab cluster"
}

checkouts = {
  "example/planning" = { path = "code/common" }
}

agent_identity = {
  jwt_audience = "//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/agents/providers/teleport"
  identities = {
    main = {
      spiffe_path           = "/devbox/agent/main"
      jwt_path              = "/run/devbox-agent-main/google/jwt"
      credential_config     = "{\"type\":\"external_account\"}"
      service_account_email = "agent-main@example-project.iam.gserviceaccount.com"
    }
    docs = {
      spiffe_path       = "/devbox/agent/docs"
      jwt_path          = "/run/devbox-agent-docs/google/jwt"
      credential_config = "{\"type\":\"external_account\"}"
    }
  }
  dev = {
    spiffe_path           = "/devbox/dev"
    jwt_path              = "/run/devbox-dev/creds/jwt_svid"
    credential_config     = "{\"type\":\"external_account\"}"
    service_account_email = "devbox-dev@example-project.iam.gserviceaccount.com"
  }
  claude_oauth_token_secret = "projects/example-project/secrets/claude-oauth-token"
}

dev_dotfiles      = "example/dotfiles"
dev_shell         = "/usr/bin/zsh"
agent_shell       = "/usr/bin/zsh"
agent_shell_files = [".zshrc"]
dev_git = {
  name        = "Example Dev"
  email       = "dev@example.com"
  signing_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleExampleExampleExampleExampleExample"
}
agent_github = {
  app_slug      = "example-agents"
  sts_url       = "https://sts.example.com"
  sts_audience  = "sts.example.com"
  default_owner = "example"
  reviewer      = "example-reviewer"
}
