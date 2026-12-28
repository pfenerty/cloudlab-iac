variable "project_id" {
  type        = string
  description = "The project the images live in."
}

variable "name_prefix" {
  type        = string
  default     = "devbox-image-"
  description = "The builder may create and delete only images whose names start with this (devbox-nixos.yml names them so; test images add test-)."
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
  default     = [".github/workflows/devbox-nixos.yml"]
  description = "The workflow files allowed to act as the builder, and only from github_branch."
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
