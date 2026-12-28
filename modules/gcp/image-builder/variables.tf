variable "project_id" {
  type        = string
  description = "The project the images, and the throwaway build VMs, live in."
}

variable "name_prefix" {
  type        = string
  default     = "devbox-image-"
  description = "The builder may create and delete only instances, disks and images whose names start with this (scripts/devbox-image names them so)."
}

variable "github_repository" {
  type        = string
  description = "OWNER/REPO whose workflow builds the images."
}

variable "github_repository_id" {
  type        = number
  description = "That repository's numeric ID: names can be reused after a rename or deletion, IDs can't."
}

variable "github_workflows" {
  type        = list(string)
  default     = [".github/workflows/devbox-image.yml", ".github/workflows/devbox-nixos.yml"]
  description = "The workflow files allowed to act as the builder, and only from github_branch: the Ubuntu image's and the NixOS image's, until the cut-over retires the first."
}

variable "github_branch" {
  type        = string
  default     = "main"
  description = "The only branch whose runs of the workflow are trusted."
}

variable "pool_id" {
  type        = string
  default     = "github-actions"
  description = "Workload Identity pool ID for GitHub Actions. A deleted pool blocks its ID for 30 days."
}

variable "region" {
  type        = string
  default     = "us-central1"
  description = "Where the images bucket (NixOS image uploads) lives."
}

variable "labels" {
  type        = map(string)
  default     = {}
  description = "Labels for the images bucket."
}

variable "github_test_workflow" {
  type        = string
  default     = ".github/workflows/devbox-nixos.yml"
  description = "The workflow file whose pull request runs may make throwaway test images (test.tf)."
}
