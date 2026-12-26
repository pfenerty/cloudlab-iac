output "workload_identity_provider" {
  description = "The provider's full name, for google-github-actions/auth's workload_identity_provider."
  value       = google_iam_workload_identity_pool_provider.devbox_image.name
}

output "service_account" {
  description = "The builder service account's email."
  value       = google_service_account.builder.email
}
