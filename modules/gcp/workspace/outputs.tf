output "teleport" {
  description = "What the Teleport root (teleport/) needs to create this workspace's Teleport resources: the VM's GCP identity, which its node and agent join tokens admit, the names this module's boot config uses, and the agent's SPIFFE path and Kubernetes clusters. Not secret."
  value = {
    project_id       = var.project_id
    zone             = local.zone
    service_account  = google_service_account.this.email
    node_token_name  = local.join_token_name
    agent_name       = local.agent_name
    agent_token_name = local.agent_token_name
    agent_spiffe_id  = var.agent_identity.spiffe_path
    agent_kubernetes = var.agent_kubernetes
  }
}

output "instance_template" {
  description = "The instance template scripts/devbox creates the VM from."
  value       = google_compute_instance_template.this.name
}

output "zone" {
  description = "The VM's zone."
  value       = local.zone
}

output "name" {
  description = "The VM's name and Teleport node name."
  value       = var.name
}

output "data_disk" {
  description = "The persistent data disk."
  value       = google_compute_disk.data.name
}

output "service_account_email" {
  description = "The VM's service account, which the Teleport join token admits."
  value       = google_service_account.this.email
}

output "github_app_key_secret" {
  description = "The secret to put the agents' GitHub App private key in, or null without agent_github_app."
  value       = try(google_secret_manager_secret.github_app_key[0].secret_id, null)
}
