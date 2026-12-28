variable "project_id" {
  type        = string
  description = "Google Cloud project to build in."
}

variable "region" {
  type        = string
  default     = "us-central1"
  description = "Region for the subnet and the snapshot schedule."
}

variable "zone" {
  type        = string
  default     = null
  description = "Zone for the VM and its data disk, which must share one. Defaults to <region>-a. The data disk can't move zones without a snapshot and restore, so pin it."
}

variable "name" {
  type        = string
  default     = "devbox"
  description = "Name of the VM and every resource here, and the VM's Teleport node name."
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.name))
    error_message = "name must be 6-30 lowercase alphanumerics and hyphens, starting with a letter: it is also a service account ID."
  }
}

variable "teleport_proxy_addr" {
  type        = string
  description = "The Teleport proxy the VM joins, as host:443. modules/gcp/teleport's proxy_addr output."
}

# renovate: datasource=github-releases depName=gravitational/teleport extractVersion=^v(?<version>.+)$
variable "teleport_version" {
  type        = string
  default     = "18.11.15"
  description = "Teleport node version. Keep it at or below the auth service's version."
  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.teleport_version))
    error_message = "teleport_version must be a bare version such as \"18.11.15\"."
  }
}

variable "machine_type" {
  type        = string
  default     = "c4a-standard-8"
  description = "Machine type. The default is 8 Axion Arm vCPUs and 32 GB. C4A takes only Hyperdisk, which is what both disks here are. The image must match its architecture."
}

variable "image" {
  type        = string
  default     = "ubuntu-os-cloud/ubuntu-2404-lts-arm64"
  description = "Boot image or image family. Must match machine_type's architecture."
}

variable "nixos_image" {
  type        = bool
  default     = false
  description = "Whether image is the NixOS devbox image (flake.nix, docs/adr/0001), which sets itself up from devbox-config: the template then carries no startup script. Otherwise image is Ubuntu (or the devbox image built on it), set up by the boot script."
}

variable "spot" {
  type        = bool
  default     = true
  description = "Run as a Spot VM: much cheaper, and Google may stop it with 30 seconds' notice. The data disk is unaffected; `devbox up` makes a new VM."
}

variable "boot_disk_size" {
  type        = number
  default     = 30
  description = "Boot disk size in GiB. It's recreated with every VM and holds nothing worth keeping."
}

variable "disk_iops" {
  type        = number
  default     = 3000
  description = "Provisioned IOPS of the boot and data disks (Hyperdisk Balanced). 3000 is what each disk gets at no charge; every IOPS above it is billed monthly, even while the VM is off."
  validation {
    condition     = var.disk_iops >= 3000
    error_message = "disk_iops is at least 3000."
  }
}

variable "disk_throughput" {
  type        = number
  default     = 140
  description = "Provisioned throughput in MiB/s of the boot and data disks (Hyperdisk Balanced). 140 is what each disk gets at no charge; more is billed monthly, even while the VM is off."
  validation {
    condition     = var.disk_throughput >= 140
    error_message = "disk_throughput is at least 140."
  }
}

variable "data_disk_name" {
  type        = string
  default     = null
  description = "The data disk's name; default <name>-data. A disk can't shrink: to make it smaller, take it out of the state (keeping it), set a new name and size, apply, and copy its files across before the next boot (the README's \"Shrinking the data disk\")."
}

variable "data_disk_size" {
  type        = number
  default     = 200
  description = "Data disk size in GiB: /home and Docker. It can grow later without downtime (resize2fs on the VM), never shrink."
}

variable "snapshot_retention_days" {
  type        = number
  default     = 7
  description = "How long daily snapshots of the data disk are kept."
}

variable "idle_minutes" {
  type        = number
  default     = 30
  description = "Minutes of continuous idleness before the VM powers itself off. Checked every 5 minutes."
}

variable "max_uptime_hours" {
  type        = number
  default     = 12
  description = "Hard cap on a VM's uptime, whatever the idle check says."
}

variable "subnet_cidr" {
  type        = string
  default     = "10.251.0.0/24"
  description = "CIDR of the workspace's own subnet. Distinct from the Teleport network's, in case they're ever routed together."
  validation {
    condition     = can(cidrnetmask(var.subnet_cidr))
    error_message = "subnet_cidr must be a valid IPv4 CIDR block."
  }
}

variable "labels" {
  type        = map(string)
  default     = {}
  description = "Labels applied to every resource here that takes them."
}

variable "agent_identities" {
  type = map(object({
    # The Linux user agent-<name>'s UID. Fixed, so its files on the data disk
    # keep their owner across VMs. Never reuse one for another identity.
    uid = number
    # Teleport kube cluster => the Kubernetes groups this identity acts as
    # there (RBAC in the cluster decides what those may do). Each cluster's
    # kube agent must carry the label cluster=<name>.
    kubernetes = optional(map(list(string)), {})
    # GitHub repositories (OWNER/REPO) this identity is the default for:
    # `devbox-agent -C` on a checkout of one runs as this identity unless
    # told otherwise (--as). A repository is at most one identity's.
    repos = optional(list(string), [])
    # GitHub through Octo STS, per owner: the repositories its token may
    # change, with what permissions, and those it may only read (Contents
    # read), such as repos its checkouts' Flox environments include. The
    # root's github.tf writes these as trust policies <name> and <name>-read.
    github = optional(map(object({
      repositories = optional(list(string), [])
      permissions  = optional(map(string), {})
      read         = optional(list(string), [])
    })), {})
  }))
  description = "The coding agents' identities, by name. Each is a Linux user (agent-<name>, in the agents group), a Teleport bot that tbot on the VM joins as, a workload identity with its own Google service account (modules/gcp/agent-identity), and optionally Kubernetes access through Teleport. One identity's user can't read another's credentials. An identity whose name was agent's (the user before identities) takes over /home/agent if its UID owns it."
  validation {
    condition     = length(var.agent_identities) > 0
    error_message = "Name at least one agent identity."
  }
  validation {
    condition     = alltrue([for n, i in var.agent_identities : can(regex("^[a-z][a-z0-9-]{0,14}[a-z0-9]$", n)) && i.uid >= 2001 && i.uid < 2100])
    error_message = "Identity names are 2-16 lowercase alphanumerics and hyphens (agent-<name> must be a valid user name); UIDs are 2001-2099 (2000 is dev, 2100 the agents group)."
  }
  validation {
    condition     = length(distinct([for i in var.agent_identities : i.uid])) == length(var.agent_identities)
    error_message = "Each agent identity needs its own UID."
  }
  validation {
    condition     = alltrue(flatten([for i in var.agent_identities : [for r in i.repos : can(regex("^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$", r))]]))
    error_message = "repos entries are OWNER/REPO."
  }
  validation {
    condition     = length(distinct(flatten([for i in var.agent_identities : [for r in i.repos : lower(r)]]))) == length(flatten([for i in var.agent_identities : i.repos]))
    error_message = "A repository can be the default for one agent identity only."
  }
}

variable "agent_kubernetes_base" {
  type        = map(list(string))
  default     = {}
  description = "Kubernetes groups every agent identity gets, per Teleport kube cluster, on top of its own agent_identities kubernetes, e.g. { homelab = [\"teleport:devagent\"] }. The cluster's RBAC decides what they may do."
}

variable "agent_kubernetes_groups" {
  type        = map(string)
  default     = {}
  description = "A plain-language description of what each Kubernetes group may do, by group name, for the access summary each agent's Claude is given (/etc/devbox/agent-access/<name>.md). Keep it in step with the cluster's RBAC; agents are also told to check with kubectl auth can-i --list. A group without one is listed by name only."
}

variable "checkouts" {
  type = map(object({
    # Where the clone goes, relative to a home directory (dev's and each
    # agent user's alike), e.g. code/ocidex. Flox includes by path
    # ({ dir = "../common" }) resolve against this layout.
    path = string
  }))
  default     = {}
  description = "Where each GitHub repository (OWNER/REPO) is cloned on the workspace, by key. Every repository an agent identity is the default for gets code/<repo> unless listed here; list the others its Flox environments include (e.g. pfenerty/planning at code/common). Written to /etc/devbox/checkouts for devbox-agent, devbox up --repo and the workspace image."
  validation {
    condition     = alltrue([for r, c in var.checkouts : can(regex("^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$", r)) && can(regex("^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$", c.path)) && !strcontains("/${c.path}/", "/../") && !strcontains("/${c.path}/", "/./")])
    error_message = "checkouts keys are OWNER/REPO; paths are relative (no leading /, no . or .. parts)."
  }
}

variable "agent_default_identity" {
  type        = string
  description = "The identity devbox-agent runs as for a plain shell or command (no -C), unless told otherwise (--as). A key of agent_identities."
  validation {
    condition     = contains(keys(var.agent_identities), var.agent_default_identity)
    error_message = "agent_default_identity must be one of agent_identities."
  }
}

variable "agent_identity" {
  type = object({
    jwt_audience = string
    # Per identity (the keys of agent_identities): its SPIFFE path, where tbot
    # writes its Google JWT, and the credential configuration that reads it.
    identities = map(object({
      spiffe_path       = string
      jwt_path          = string
      credential_config = string
      # Named in the identity's access summary.
      service_account_email = optional(string)
    }))
    # The person's own identity (the dev user), the same way, or null: dev
    # then has no Google credential but its own gcloud login.
    dev = optional(object({
      spiffe_path           = string
      jwt_path              = string
      credential_config     = string
      service_account_email = optional(string)
    }))
    # Secret Manager secrets with the agents' Claude credentials: the Console
    # agents workspace's API key, and a `claude setup-token` token for your
    # subscription. agent_claude_auth picks the one in use.
    anthropic_api_key_secret  = optional(string)
    claude_oauth_token_secret = optional(string)
  })
  description = "The agent identities' Google side, from modules/gcp/agent-identity: tbot on the VM gets each identity's user JWTs for its SPIFFE path and this audience, and its Google credential configuration reads them."
  validation {
    condition     = toset(keys(var.agent_identity.identities)) == toset(keys(var.agent_identities))
    error_message = "agent_identity.identities must cover exactly the agent_identities (pass keys(agent_identities) to modules/gcp/agent-identity)."
  }
}

variable "agent_claude_auth" {
  type        = string
  default     = "subscription"
  description = "How the agent users' Claude Code authenticates. subscription: your Claude plan, through a `claude setup-token` token (agent_identity.claude_oauth_token_secret); its usage counts against your plan and is yours at Anthropic. api_key: the Anthropic Console agents workspace's API key (agent_identity.anthropic_api_key_secret), billed and logged apart from you."
  validation {
    condition     = contains(["subscription", "api_key"], var.agent_claude_auth)
    error_message = "agent_claude_auth must be subscription or api_key."
  }
}

variable "dev_dotfiles" {
  type        = string
  default     = null
  description = "dev's dotfiles, as a chezmoi source repository on GitHub (OWNER/REPO), applied once per data disk at dev's first interactive login with a forwarded SSH agent (devbox-dotfiles). Their tools come from devbox-base, so add any they need there. null: none."
  validation {
    condition     = var.dev_dotfiles == null || can(regex("^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$", var.dev_dotfiles))
    error_message = "dev_dotfiles is OWNER/REPO."
  }
}

variable "dev_shell" {
  type        = string
  default     = "/bin/bash"
  description = "dev's login shell: /bin/bash or /usr/bin/zsh. Both get devbox-base at login."
  validation {
    condition     = contains(["/bin/bash", "/usr/bin/zsh"], var.dev_shell)
    error_message = "dev_shell is /bin/bash or /usr/bin/zsh."
  }
}

variable "agent_shell" {
  type        = string
  default     = "/bin/bash"
  description = "The agent users' interactive shell, for `devbox-agent` with no command: /bin/bash or /usr/bin/zsh. Commands (Claude Code's included) always run in bash with a clean environment."
  validation {
    condition     = contains(["/bin/bash", "/usr/bin/zsh"], var.agent_shell)
    error_message = "agent_shell is /bin/bash or /usr/bin/zsh."
  }
}

variable "agent_shell_files" {
  type        = list(string)
  default     = []
  description = "Paths in dev's home (relative, e.g. .zshrc or .config/starship.toml) that devbox-agent copies into the agent user's home at each launch: the cosmetic part of your shell (prompt, plugins, themes). Copies go one way, dev to agent. Never list git config, hooks, credentials, or anything holding a token (atuin's account data, ~/.config/gh)."
  validation {
    condition     = alltrue([for f in var.agent_shell_files : can(regex("^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$", f)) && !strcontains("/${f}/", "/../") && !can(regex("^\\.(gitconfig|config/git|config/gh|ssh|gnupg|local/share/atuin|claude|docker|kube)(/|$)", f))])
    error_message = "agent_shell_files are relative paths in dev's home, and may not be git config, gh, SSH, GnuPG, atuin data, Claude, Docker or kube config."
  }
}

variable "dev_git" {
  type = object({
    name        = string
    email       = string
    signing_key = string
  })
  default     = null
  description = "dev's git identity: name, email, and the SSH public key commits and tags are signed with (an `ssh-ed25519 ...` line). The private key stays on your Mac; git on the box signs through the ssh-agent Rex or `ssh -A` forwards. null: leave dev's git config alone."
}

variable "agent_github" {
  type = object({
    # The GitHub App Octo STS mints tokens with: its slug, for the bot's
    # commit identity (APP-SLUG[bot]).
    app_slug = string
    # Octo STS (modules/gcp/octo-sts): its base URL, and the audience the
    # agents' JWTs for it carry (its domain).
    sts_url      = string
    sts_audience = string
    # The owner whose token gh uses outside a GitHub checkout.
    default_owner = string
    # The person whose approval agents' PRs need: agents' gh adds them as
    # reviewer on `gh pr create`, refuses `gh pr merge`, and agents' Claude
    # is told so. null: none of that.
    reviewer = optional(string)
  })
  default     = null
  description = "How agent users reach GitHub: through Octo STS, which trades each identity's Teleport JWT-SVID for a 1-hour installation token of the App, limited to what that identity's trust policy grants (the root's github.tf writes the policies). Nothing on the VM holds a GitHub key. git and gh ask for a token for the repo's owner. The root's github.tf keeps the App off those repos' default branches. null: no GitHub access for agents."
}

variable "claude_sandbox_domains" {
  type = list(string)
  default = [
    "github.com", "*.github.com", "*.githubusercontent.com", "ghcr.io",
    "*.googleapis.com", "accounts.google.com",
    "cache.nixos.org", "*.flox.dev",
    "registry.npmjs.org", "registry.yarnpkg.com",
    "proxy.golang.org", "sum.golang.org",
    "pypi.org", "files.pythonhosted.org",
    "crates.io", "*.crates.io",
  ]
  description = "Hosts Claude Code's sandboxed Bash commands reach without asking, on top of the Teleport proxy and Octo STS (added from teleport_proxy_addr and agent_github). Another host prompts in an interactive session. Wildcards are *.domain only."
}
