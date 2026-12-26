output "teleport_proxy_addr" {
  description = "The Teleport proxy, as tsh and agents take it."
  value       = module.teleport.proxy_addr
}

output "teleport_public_ip" {
  description = "The proxy's static IP. teleport.pfenerty.dev and *.teleport.pfenerty.dev must resolve to it (Cloudflare, DNS-only)."
  value       = module.teleport.public_ip
}

output "teleport_ssh" {
  description = "Host shell for administration, through IAP."
  value       = "gcloud compute ssh ${module.teleport.instance_name} --zone ${module.teleport.zone} --tunnel-through-iap --project ${local.project_id}"
}

output "workspace_instance_template" {
  description = "The template scripts/devbox creates the dev workspace VM from."
  value       = module.workspace.instance_template
}

output "agent_service_accounts" {
  description = "Each agent identity's Google service account."
  value       = { for name, i in module.agent_identity.identities : name => i.service_account_email }
}

output "octo_sts_url" {
  description = "Octo STS's base URL. Its host is the audience callers' tokens must carry."
  value       = module.octo_sts.url
}

output "octo_sts_github_app_key" {
  description = "The KMS key the GitHub App's private key is imported into (modules/gcp/octo-sts/README.md)."
  value       = module.octo_sts.github_app_key
}

output "teleport_inputs" {
  description = "Read by the Teleport root (teleport/) through remote state: what it needs to create the workspace's Teleport resources. Not secret."
  value = {
    workspace = module.workspace.teleport
  }
}

output "devbox_image" {
  description = "scripts/devbox-image's settings: where and how to build the devbox image so it matches the workspace's template. Not secret; also the DEVBOX_IMAGE_CONFIG repository variable."
  value       = local.devbox_image_config
}
