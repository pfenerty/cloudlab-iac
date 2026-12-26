variable "project_id" {
  type        = string
  description = "Google Cloud project for the pool and the service account."
}

variable "name" {
  type        = string
  default     = "devbox-agent"
  description = "Prefix of each identity's service account ID: <name>-<identity>, at most 30 characters."
}

variable "identities" {
  type        = list(string)
  description = "The agent identities (the workspace's agent_identities keys). Each gets a service account, impersonable only by its SPIFFE ID, <spiffe_prefix>/<identity>."
  validation {
    condition     = alltrue([for i in var.identities : can(regex("^[a-z][a-z0-9-]*[a-z0-9]$", i))])
    error_message = "Identity names are lowercase alphanumerics and hyphens, starting with a letter."
  }
}

variable "teleport_cluster_name" {
  type        = string
  description = "The Teleport cluster's name: the JWT issuer's host and the SPIFFE trust domain."
}

variable "spiffe_prefix" {
  type        = string
  default     = "/devbox/agent"
  description = "Path prefix of the identities' SPIFFE IDs: an identity's is <prefix>/<identity>, as its Teleport workload_identity resource sets it."
  validation {
    condition     = startswith(var.spiffe_prefix, "/") && !endswith(var.spiffe_prefix, "/")
    error_message = "spiffe_prefix must start with / and not end with one."
  }
}

variable "dev" {
  type = object({
    account_id  = optional(string, "devbox-dev")
    spiffe_path = optional(string, "/devbox/dev")
    jwt_path    = optional(string, "/run/devbox-dev/creds/jwt_svid")
  })
  default     = null
  description = "The person on the workspace (its dev user), as an identity of its own: a service account impersonable only by this SPIFFE ID, with the same pool and no key. null for none. Grant it access through the dev output's service_account_member."
  validation {
    condition     = var.dev == null || startswith(try(var.dev.spiffe_path, "/"), "/")
    error_message = "dev.spiffe_path must start with /."
  }
}

variable "pool_id" {
  type        = string
  default     = "teleport"
  description = "ID of the workload identity pool and its provider. A deleted ID can't be reused for 30 days."
}

variable "jwt_path_format" {
  type        = string
  default     = "/run/devbox-agent-%s/creds/jwt_svid"
  description = "Where tbot writes each identity's JWT on the workload, for its credential configuration: a format string taking the identity name."
}

variable "secrets" {
  type = map(object({
    description = string
    # The identities whose service accounts may read it. Only those that use
    # it: the Claude credential agent_claude_auth doesn't pick needs none.
    readers = optional(list(string), [])
  }))
  default = {
    agent-anthropic-api-key = {
      description = "Claude API key from the Anthropic Console's agents workspace, for Claude Code as the agent users"
    }
    agent-claude-oauth-token = {
      description = "Claude Code token for the user's subscription (claude setup-token), for Claude Code as the agent users"
    }
  }
  description = "Secrets for agent identities, by ID: what each holds, and which identities may read it (none unless listed). Only the containers are created; add each value with gcloud."
  validation {
    condition     = alltrue(flatten([for s in var.secrets : [for r in s.readers : contains(var.identities, r)]]))
    error_message = "A secret's readers must be identities."
  }
}
