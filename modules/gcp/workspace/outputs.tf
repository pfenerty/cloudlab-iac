output "teleport" {
  description = "What the Teleport root (teleport/) needs to create this workspace's Teleport resources: the VM's GCP identity, which its node and agent join tokens admit, the names this module's boot config uses, each agent identity's bot, SPIFFE path and Kubernetes clusters, and dev's bot. Not secret."
  value = {
    project_id      = var.project_id
    zone            = local.zone
    service_account = google_service_account.this.email
    node_token_name = local.join_token_name
    # The Linux login with root on the VM (startup.sh.tftpl). Only the
    # Teleport role that requires per-session MFA grants it.
    admin_login = "devbox-admin"
    agents = {
      for name, a in local.agents : name => {
        bot_name    = a.bot_name
        token_name  = a.token_name
        spiffe_path = a.spiffe_path
        kubernetes  = a.kubernetes
      }
    }
    # The person's identity (dev), or null: a bot like an agent's, with only
    # its workload identity.
    dev = local.dev_identity == null ? null : {
      bot_name    = local.dev_identity.bot_name
      token_name  = local.dev_identity.token_name
      spiffe_path = local.dev_identity.spiffe_path
    }
  }
}

output "agent_users" {
  description = "Each agent identity's Linux user on the VM."
  value       = { for name, a in local.agents : name => a.user }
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

output "image_build" {
  description = "What scripts/devbox-image builds the devbox image with, so it matches this template: machine type, subnetwork, boot disk size, Teleport version, and the repositories whose Flox environments it preloads (every mapped checkout). Not secret."
  value = {
    machine_type      = var.machine_type
    subnetwork        = google_compute_subnetwork.this.self_link
    disk_size_gb      = var.boot_disk_size
    teleport_version  = var.teleport_version
    base_image_family = "ubuntu-2404-lts-arm64"
    repos             = sort(keys(local.checkouts))
  }
}
