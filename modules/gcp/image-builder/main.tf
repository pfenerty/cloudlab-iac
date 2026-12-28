# Who builds the devbox image (.github/workflows/devbox-nixos.yml): that
# GitHub Actions workflow, on one branch of one repository, through Workload
# Identity Federation. No key anywhere.
#
# GitHub signs each job's OIDC token; Google accepts it only from that
# repository (by ID), that workflow file and that branch, and lets only those
# runs act as the builder service account. Its role covers turning an upload
# into an image and pruning the family, and an IAM condition limits it to
# images named name_prefix*: it can't touch the devbox, its data disk, or
# anything else here. Uploads go through the images bucket (storage.tf).

locals {
  workflow_refs = [for w in var.github_workflows : "${var.github_repository}/${w}@refs/heads/${var.github_branch}"]
}

# A deleted pool or provider lingers for 30 days and blocks its ID from reuse.
resource "google_iam_workload_identity_pool" "github" {
  project                   = var.project_id
  workload_identity_pool_id = var.pool_id
  display_name              = "GitHub Actions"
  description               = "GitHub Actions workflows, each trusted by its provider's condition"
}

resource "google_iam_workload_identity_pool_provider" "devbox_image" {
  # checkov:skip=CKV_GCP_125:The condition pins the repository by ID (stronger than by name), the branch and the workflow file; checkov looks only for assertion.repository
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "devbox-image"
  display_name                       = "devbox image workflow"
  description                        = "${join(", ", var.github_workflows)} on ${var.github_branch} only"

  attribute_mapping = {
    "google.subject"          = "assertion.sub"
    "attribute.repository_id" = "assertion.repository_id"
  }
  # Any other repository, workflow or branch is refused before IAM is asked.
  attribute_condition = join(" && ", [
    "assertion.repository_id == \"${var.github_repository_id}\"",
    "assertion.ref == \"refs/heads/${var.github_branch}\"",
    "assertion.job_workflow_ref in ${jsonencode(local.workflow_refs)}",
  ])

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account" "builder" {
  project      = var.project_id
  account_id   = "devbox-image-builder"
  display_name = "devbox image builder"
  description  = "Builds the devbox images; acted as only by ${join(", ", var.github_workflows)} on ${var.github_branch}"
}

resource "google_service_account_iam_member" "workflow" {
  service_account_id = google_service_account.builder.name
  role               = "roles/iam.workloadIdentityUser"
  # By repository ID, not subject: GitHub's subject format varies (this
  # repository uses immutable, ID-based subjects). The provider's condition
  # has already pinned the repository, workflow file and branch.
  member = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.repository_id/${var.github_repository_id}"
}

resource "google_project_iam_custom_role" "builder" {
  project     = var.project_id
  role_id     = "devboxImageBuilder"
  title       = "devbox image builder"
  description = "Make devbox images from uploads and prune their family (devbox-nixos.yml)"
  permissions = [
    "compute.images.create",
    "compute.images.delete",
    "compute.images.get",
    "compute.images.list",
    "compute.images.setLabels",
    "compute.globalOperations.get",
  ]
}

# Images: only the builder's own, by name. The role's other permission
# (operations) isn't on one.
resource "google_project_iam_member" "builder" {
  project = var.project_id
  role    = google_project_iam_custom_role.builder.id
  member  = google_service_account.builder.member

  condition {
    title       = "${trimsuffix(var.name_prefix, "-")} images only"
    description = "Images named ${var.name_prefix}*"
    expression = join(" || ", [
      "!(resource.type == \"compute.googleapis.com/Image\")",
      "resource.name.extract(\"/images/{name}\").startsWith(\"${var.name_prefix}\")",
    ])
  }
}
