variable "project_id" {
  type        = string
  description = "The Google Cloud project."
}

variable "region" {
  type        = string
  description = "Region for the Cloud Run service, the image mirror and the KMS key ring."
}

variable "name" {
  type        = string
  default     = "octo-sts"
  description = "Name of the Cloud Run service, its service account, KMS key ring and image mirror. Part of the service's URL, and so of the audience callers' tokens must carry."
}

# renovate: datasource=docker depName=ghcr.io/octo-sts/app
variable "image" {
  type        = string
  default     = "octo-sts/app:0.14.4@sha256:d679133fa8b824718f828290bdb1a6353c32989718cc31418a0bb783a20781d9"
  description = "The Octo STS image, as a path on ghcr.io (pinned by digest). Cloud Run pulls it through this module's Artifact Registry mirror of ghcr.io."
}

variable "allowed_issuers" {
  type        = list(string)
  description = "The only OIDC issuers whose tokens Octo STS accepts (OCTOSTS_ALLOWED_ISSUERS), exact strings. Trust policies can narrow further, never widen."

  validation {
    condition     = length(var.allowed_issuers) > 0
    error_message = "Name at least one issuer: an empty list means any issuer."
  }
}

variable "github_app" {
  type = object({
    # The App's numeric ID (its settings page, "App ID"), not the client ID.
    id = number
    # The KMS key version holding the App's private key. 1 after the first
    # import; a key rotation imports a new version.
    key_version = optional(number, 1)
  })
  default     = null
  description = "The GitHub App Octo STS mints installation tokens with. Its private key lives only in this module's KMS key, imported by hand (README.md). null: create the key, service account and mirror but not the service, until the key has been imported."
}

variable "deletion_protection" {
  type        = bool
  default     = true
  description = "Cloud Run deletion protection for the service."
}

variable "labels" {
  type        = map(string)
  default     = {}
  description = "Labels for every resource that takes them."
}
