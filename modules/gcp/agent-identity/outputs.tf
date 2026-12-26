output "identities" {
  description = "Per identity: its service account, SPIFFE path and ID, where tbot must write its JWT, and its Google credential configuration (JSON; not a secret)."
  value = {
    for name, i in local.identities : name => {
      service_account_email  = google_service_account.agent[name].email
      service_account_member = google_service_account.agent[name].member
      spiffe_path            = i.spiffe_path
      spiffe_id              = i.spiffe_id
      jwt_path               = i.jwt_path
      credential_config      = local.credential_configs[name]
    }
  }
}

output "dev" {
  description = "The person's identity (var.dev), or null: its service account, SPIFFE path and ID, where tbot must write its JWT, and its Google credential configuration (JSON; not a secret)."
  value = var.dev == null ? null : {
    service_account_email  = google_service_account.dev[0].email
    service_account_member = google_service_account.dev[0].member
    spiffe_path            = var.dev.spiffe_path
    spiffe_id              = local.dev_spiffe_id
    jwt_path               = var.dev.jwt_path
    credential_config      = local.credential_config["dev"]
  }
}

output "jwt_audience" {
  description = "The audience tbot must request for the identities' Google JWTs."
  value       = "https://iam.googleapis.com/${local.provider_name}"
}

output "secret_ids" {
  description = "Secrets the agent can read. Each needs its value added by hand."
  value       = { for k, s in google_secret_manager_secret.agent : k => s.secret_id }
}

output "anthropic_api_key_secret" {
  description = "The secret holding the agents' Claude API key, or null if it isn't one of var.secrets."
  value       = try(google_secret_manager_secret.agent["agent-anthropic-api-key"].secret_id, null)
}

output "claude_oauth_token_secret" {
  description = "The secret holding a `claude setup-token` token for agents, or null if it isn't one of var.secrets."
  value       = try(google_secret_manager_secret.agent["agent-claude-oauth-token"].secret_id, null)
}
