output "domain" {
  description = "Octo STS's domain: the audience callers' tokens must carry (trust policies that name no audience require it)."
  value       = local.domain
}

output "url" {
  description = "The exchange endpoint's base URL: GET <url>/sts/exchange?scope=OWNER&identity=NAME, with the OIDC token as a Bearer token."
  value       = "https://${local.domain}"
}

output "service_account_email" {
  description = "The service account Octo STS runs as."
  value       = google_service_account.this.email
}

output "github_app_key" {
  description = "The KMS key to import the GitHub App's private key into (README.md)."
  value       = google_kms_crypto_key.github_app.id
}
