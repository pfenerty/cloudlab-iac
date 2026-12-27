# Test images from pull requests (.github/workflows/devbox-nixos.yml): a PR's
# NixOS build goes straight into GCE as a throwaway image, for
# scripts/devbox-nixos-image test to boot.
#
# Branch code runs here, and agents push branches, so this identity can do
# nothing that matters: create and delete images named devbox-image-test-*
# (family devbox-nixos-test, which no template boots) and write uploads
# under test/ in the images bucket. It can't touch the real builder's images
# or uploads, or act as the builder.
#
# Its own pool: the builder trusts any token in its pool that carries this
# repository's ID (main.tf), so a PR provider there would let PR code act as
# the builder.
#
# Nothing piles up: the workflow deletes each upload once its image exists
# and keeps only the newest two test images, and the bucket deletes test/
# uploads after a day regardless.
resource "google_iam_workload_identity_pool" "github_test" {
  project                   = var.project_id
  workload_identity_pool_id = "${var.pool_id}-test"
  display_name              = "GitHub Actions (PR tests)"
  description               = "Pull request workflows: throwaway test images only"
}

resource "google_iam_workload_identity_pool_provider" "devbox_image_test" {
  # checkov:skip=CKV_GCP_125:The condition pins the repository by ID (stronger than by name), the event and the workflow file; checkov looks only for assertion.repository
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.github_test.workload_identity_pool_id
  workload_identity_pool_provider_id = "devbox-image-test"
  display_name                       = "devbox image PR tests"
  description                        = "${var.github_repository}'s ${var.github_test_workflow} on pull requests"

  attribute_mapping = {
    "google.subject"          = "assertion.sub"
    "attribute.repository_id" = "assertion.repository_id"
  }
  # Fork PRs get no OIDC token; this repository's branches do.
  attribute_condition = join(" && ", [
    "assertion.repository_id == \"${var.github_repository_id}\"",
    "assertion.event_name == \"pull_request\"",
    "assertion.job_workflow_ref.startsWith(\"${var.github_repository}/${var.github_test_workflow}@\")",
  ])

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account" "tester" {
  project      = var.project_id
  account_id   = "devbox-image-tester"
  display_name = "devbox image tester"
  description  = "Makes throwaway devbox-image-test-* images from pull requests"
}

resource "google_service_account_iam_member" "tester_workflow" {
  service_account_id = google_service_account.tester.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github_test.name}/attribute.repository_id/${var.github_repository_id}"
}

resource "google_project_iam_custom_role" "tester" {
  project     = var.project_id
  role_id     = "devboxImageTester"
  title       = "devbox image tester"
  description = "Make and delete throwaway devbox test images (devbox-nixos.yml on pull requests)"
  permissions = [
    "compute.images.create",
    "compute.images.delete",
    "compute.images.get",
    "compute.images.list",
    "compute.images.setLabels",
    "compute.globalOperations.get",
  ]
}

resource "google_project_iam_member" "tester" {
  project = var.project_id
  role    = google_project_iam_custom_role.tester.id
  member  = google_service_account.tester.member

  condition {
    title       = "test images only"
    description = "Images named ${var.name_prefix}test-*"
    expression = join(" || ", [
      "!(resource.type == \"compute.googleapis.com/Image\")",
      "resource.name.extract(\"/images/{name}\").startsWith(\"${var.name_prefix}test-\")",
    ])
  }
}

resource "google_storage_bucket_iam_member" "tester" {
  bucket = google_storage_bucket.images.name
  role   = "roles/storage.objectUser"
  member = google_service_account.tester.member

  condition {
    title       = "test uploads only"
    description = "Objects under test/, and listing the bucket (gcloud storage cp lists first)"
    expression = join(" || ", [
      "resource.name == \"projects/_/buckets/${google_storage_bucket.images.name}\"",
      "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.images.name}/objects/test/\")",
    ])
  }
}
