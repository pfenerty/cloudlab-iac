output "workload_identity_provider" {
  description = "The provider's full name, for google-github-actions/auth's workload_identity_provider."
  value       = google_iam_workload_identity_pool_provider.devbox_image.name
}

output "service_account" {
  description = "The builder service account's email."
  value       = google_service_account.builder.email
}

output "images_bucket" {
  description = "The bucket NixOS image builds are uploaded to before becoming GCE images."
  value       = google_storage_bucket.images.name
}

output "test_workload_identity_provider" {
  description = "The PR test provider's full name, for devbox-nixos.yml's google-github-actions/auth."
  value       = google_iam_workload_identity_pool_provider.devbox_image_test.name
}

output "test_service_account" {
  description = "The PR test service account's email."
  value       = google_service_account.tester.email
}
