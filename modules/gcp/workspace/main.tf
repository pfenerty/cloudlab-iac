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

  # Each identity's access summary (agent-access.md.tftpl): its Kubernetes
  # clusters and groups, GitHub grants and Google service account, rendered
  # from the same data that grants them.
  agent_access_md = {
    for name, a in local.agents : name => templatefile("${path.module}/agent-access.md.tftpl", {
      name            = name
      user            = a.user
      kubeconfig      = a.kubeconfig
      kubernetes      = a.kubernetes
      group_docs      = var.agent_kubernetes_groups
      app_slug        = try(var.agent_github.app_slug, "")
      github          = var.agent_github == null ? {} : var.agent_identities[name].github
      reviewer        = try(coalesce(var.agent_github.reviewer), "")
      service_account = try(coalesce(var.agent_identity.identities[name].service_account_email), "")
    })
  }

  zone        = var.zone != null ? var.zone : "${var.region}-a"
  network_tag = var.name

  # Google's documented range for IAP TCP forwarding.
  iap_range = "35.235.240.0/20"
}

# Claude Code's managed settings, for every user on the box (managed settings
# can't be scoped to a user), which nothing in a user's or a repository's
# settings overrides:
#   - a SessionStart hook (claude-session-context.sh): it warns when Claude
#     runs as dev, and tells agents' Claude its identity and how its PRs merge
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

# The boot script, rendered from the module's inputs alone (no resource
# attributes), so CI can render it with sample values and shellcheck it:
# scripts/check-boot-script.
locals {
  startup_script = templatefile("${path.module}/startup.sh.tftpl", {
    teleport_version = var.teleport_version
    idle_minutes     = var.idle_minutes
    max_uptime_hours = var.max_uptime_hours
    teleport_config = templatefile("${path.module}/teleport.yaml.tftpl", {
      node_name  = var.name
      proxy_addr = var.teleport_proxy_addr
      token_name = local.join_token_name
    })
    project_id                = var.project_id
    devbox_agent              = trimsuffix(file("${path.module}/devbox-agent.sh"), "\n")
    devbox_dev_claude         = trimsuffix(file("${path.module}/devbox-dev-claude.sh"), "\n")
    default_agent             = var.agent_default_identity
    devbox_agent_workspace    = trimsuffix(file("${path.module}/devbox-agent-workspace.sh"), "\n")
    devbox_agent_env          = trimsuffix(file("${path.module}/devbox-agent-env.sh"), "\n")
    devbox_check              = trimsuffix(file("${path.module}/devbox-check.sh"), "\n")
    devbox_base_env_json      = trimsuffix(file("${path.module}/env/devbox-base/.flox/env.json"), "\n")
    devbox_base_manifest      = trimsuffix(file("${path.module}/env/devbox-base/.flox/env/manifest.toml"), "\n")
    devbox_base_lock          = trimsuffix(file("${path.module}/env/devbox-base/.flox/env/manifest.lock"), "\n")
    devbox_base_profile       = trimsuffix(file("${path.module}/devbox-base-profile.sh"), "\n")
    devbox_packages           = file("${path.module}/devbox-packages.sh")
    devbox_repo               = trimsuffix(file("${path.module}/devbox-repo.sh"), "\n")
    devbox_dotfiles           = trimsuffix(file("${path.module}/devbox-dotfiles.sh"), "\n")
    dev_dotfiles              = try(coalesce(var.dev_dotfiles), "")
    dev_shell                 = var.dev_shell
    agent_shell               = var.agent_shell
    agent_shell_files         = var.agent_shell_files
    checkouts                 = local.checkouts
    claude_session_context    = trimsuffix(file("${path.module}/claude-session-context.sh"), "\n")
    claude_managed_settings   = local.claude_managed_settings
    claude_sandbox_write      = local.claude_sandbox_write
    github_reviewer           = try(coalesce(var.agent_github.reviewer), "")
    dockerd_rootless          = trimsuffix(file("${path.module}/dockerd-rootless.sh"), "\n")
    claude_auth               = var.agent_claude_auth
    anthropic_api_key_secret  = coalesce(var.agent_identity.anthropic_api_key_secret, "-")
    claude_oauth_token_secret = coalesce(var.agent_identity.claude_oauth_token_secret, "-")
    dev_git                   = var.dev_git
    github_app_slug           = try(var.agent_github.app_slug, "")
    github_sts_url            = try(var.agent_github.sts_url, "")
    github_default_owner      = try(var.agent_github.default_owner, "")
    # dev's identity, or nothing (dev_tbot_config empty).
    dev_credential_config = try(var.agent_identity.dev.credential_config, "")
    dev_tbot_config = local.dev_identity == null ? "" : templatefile("${path.module}/tbot.yaml.tftpl", {
      identity          = "dev"
      user              = "dev"
      state_dir         = "/var/lib/devbox-dev-tbot"
      proxy_addr        = var.teleport_proxy_addr
      token_name        = local.dev_identity.token_name
      workload_identity = local.dev_identity.bot_name
      jwt_audience      = var.agent_identity.jwt_audience
      jwt_dir           = dirname(local.dev_identity.jwt_path)
      github_audience   = ""
      github_dir        = ""
      kube_clusters     = []
      kube_dir          = ""
    })
    # Each agent identity's user, its credentials' paths, and its tbot.
    agents = [
      for name, a in local.agents : merge(a, {
        name              = name
        credential_config = var.agent_identity.identities[name].credential_config
        # What the identity can reach, for its Claude (the SessionStart hook)
        # and for it to re-read: /etc/devbox/agent-access/<name>.md.
        access_md = local.agent_access_md[name]
        access_hook = jsonencode({
          hookSpecificOutput = {
            hookEventName     = "SessionStart"
            additionalContext = local.agent_access_md[name]
          }
        })
        tbot_config = templatefile("${path.module}/tbot.yaml.tftpl", {
          identity          = name
          user              = a.user
          state_dir         = "/var/lib/devbox-agent-${name}-tbot"
          proxy_addr        = var.teleport_proxy_addr
          token_name        = a.token_name
          workload_identity = a.bot_name
          jwt_audience      = var.agent_identity.jwt_audience
          jwt_dir           = dirname(a.jwt_path)
          github_audience   = try(var.agent_github.sts_audience, "")
          github_dir        = "${a.run_dir}/github"
          kube_clusters     = keys(a.kubernetes)
          kube_dir          = a.kube_dir
        })
      })
    ]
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

  # The devbox tool's config (config.tf) for both images; the boot script
  # only for Ubuntu (the NixOS image's devbox-setup reads devbox-config).
  metadata = merge({
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
    devbox-config          = local.devbox_config
  }, var.nixos_image ? {} : { startup-script = local.startup_script })

  # A new template replaces the old one; the next VM scripts/devbox creates
  # uses it. A running VM is never touched.
  lifecycle {
    create_before_destroy = true
  }
}
