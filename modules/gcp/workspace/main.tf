# The cloud dev workspace: a spot Arm VM that exists only while it's used, and
# a persistent disk that holds everything worth keeping.
#
# Terraform owns the long-lived pieces: the network, the service account, the
# data disk and its snapshot schedule, and an instance template. The VM itself
# is created from the template by scripts/devbox and deleted again by it. The
# VM powers itself off when idle, and the next `devbox up` replaces it with a
# fresh one, so nothing outside the data disk survives from one day to the
# next.
#
# Nothing reaches the VM from the internet. It dials out to Teleport, which is
# how people reach it, and SSH is open only to IAP for break-glass.

locals {
  # Every repository's clone path: var.checkouts, plus code/<repo> for each
  # repository an identity is the default for and checkouts doesn't list.
  checkouts = merge(
    { for r in flatten([for i in var.agent_identities : i.repos]) : lower(r) => "code/${split("/", r)[1]}" },
    { for r, c in var.checkouts : lower(r) => c.path },
  )

  zone        = var.zone != null ? var.zone : "${var.region}-a"
  network_tag = var.name

  # Google's documented range for IAP TCP forwarding.
  iap_range = "35.235.240.0/20"
}

# Claude Code's managed settings, for every user on the box (managed settings
# can't be scoped to a user), which nothing in a user's or a repository's
# settings overrides:
#   - a SessionStart hook (the devbox tool's claude-session-context,
#     internal/box): it warns when Claude runs as dev, and tells agents'
#     Claude its identity and how its PRs merge
#   - the sandbox (bubblewrap) for the Bash tool: writes only in the session's
#     working directory, $TMPDIR and the caches below; network only through
#     Claude Code's proxy, to claude_sandbox_domains without asking. It
#     refuses to start without the sandbox, and nothing retries a command
#     outside it. docker runs outside: it's the user's own rootless daemon,
#     and can do nothing the user can't. dev's Claude is sandboxed too: dev
#     holds your forwarded SSH agent and gcloud login.
locals {
  claude_sandbox_write = ["~/.cache", "~/.npm", "~/go", "~/.cargo"]
  claude_sandbox_domains = distinct(compact(concat(var.claude_sandbox_domains, [
    split(":", var.teleport_proxy_addr)[0],
    try(regex("^https://([^/:]+)", var.agent_github.sts_url)[0], ""),
  ])))
  claude_managed_settings = jsonencode({
    hooks = {
      SessionStart = [{
        hooks = [{ type = "command", command = "/usr/local/lib/devbox/claude-session-context" }]
      }]
    }
    sandbox = {
      enabled                   = true
      failIfUnavailable         = true
      allowUnsandboxedCommands  = false
      excludedCommands          = ["docker"]
      enableWeakerNestedSandbox = false
      allowNestedUserNamespaces = false
      filesystem = {
        allowWrite = local.claude_sandbox_write
        disabled   = false
      }
      network = {
        allowedDomains      = local.claude_sandbox_domains
        allowAllUnixSockets = false
      }
    }
  })
}

resource "google_compute_network" "this" {
  project                 = var.project_id
  name                    = var.name
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "this" {
  # checkov:skip=CKV_GCP_26:One VM; flow logs are billed, and Teleport's audit log records sessions
  project                  = var.project_id
  name                     = var.name
  region                   = var.region
  network                  = google_compute_network.this.id
  ip_cidr_range            = var.subnet_cidr
  private_ip_google_access = true
}

# The only ingress rule. Teleport sessions arrive over the VM's own outbound
# tunnel to the proxy, so they need no rule at all.
resource "google_compute_firewall" "iap_ssh" {
  project       = var.project_id
  name          = "${var.name}-iap-ssh"
  network       = google_compute_network.this.id
  description   = "Break-glass SSH through Identity-Aware Proxy only"
  direction     = "INGRESS"
  source_ranges = [local.iap_range]
  target_tags   = [local.network_tag]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_instance_template" "this" {
  # checkov:skip=CKV_GCP_40:Egress only (no NAT gateway); the only ingress rule admits IAP
  project      = var.project_id
  name_prefix  = "${var.name}-"
  machine_type = var.machine_type
  tags         = [local.network_tag]
  labels       = merge(var.labels, { devbox-template = var.name })

  disk {
    boot         = true
    auto_delete  = true
    source_image = var.image
    disk_type    = "hyperdisk-balanced"
    disk_size_gb = var.boot_disk_size
    labels       = var.labels

    provisioned_iops       = var.disk_iops
    provisioned_throughput = var.disk_throughput
  }

  # The data disk, attached read-write by name. A template that does this can
  # only create one VM at a time, which is the point.
  disk {
    boot        = false
    auto_delete = false
    source      = google_compute_disk.data.name
    device_name = "data"
    mode        = "READ_WRITE"
  }

  network_interface {
    subnetwork = google_compute_subnetwork.this.id

    # An ephemeral public address, for egress only: there's no NAT gateway,
    # and no firewall rule admits anything but IAP.
    access_config {}
  }

  scheduling {
    provisioning_model          = var.spot ? "SPOT" : "STANDARD"
    preemptible                 = var.spot
    automatic_restart           = false
    on_host_maintenance         = "TERMINATE"
    instance_termination_action = var.spot ? "STOP" : null
  }

  service_account {
    email  = google_service_account.this.email
    scopes = ["cloud-platform"]
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  # The devbox tool's config (config.tf), which the image's devbox-setup
  # reads at boot and rebuilds the box from (nix/boot.nix). No startup
  # script: the image runs none.
  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
    devbox-config          = local.devbox_config
  }

  # A new template replaces the old one; the next VM scripts/devbox creates
  # uses it. A running VM is never touched.
  lifecycle {
    create_before_destroy = true
  }
}
