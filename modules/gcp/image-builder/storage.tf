# Where NixOS image builds land on their way to becoming GCE images (the
# devbox flake's googleComputeImage, a .raw.tar.gz). An image, once made,
# doesn't need its upload, so uploads are deleted after a week.
resource "google_storage_bucket" "images" {
  # checkov:skip=CKV_GCP_62:Only the builder writes it, and its uploads live a week; access logs would be another bucket to pay for
  # checkov:skip=CKV_GCP_78:Uploads are build outputs, rebuilt from the flake's lock; no history to keep
  project  = var.project_id
  name     = "${var.project_id}-devbox-images"
  location = var.region
  labels   = var.labels

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true

  lifecycle_rule {
    condition {
      age = 7
    }
    action {
      type = "Delete"
    }
  }

  # Pull requests' test uploads (test.tf): the workflow deletes each one
  # once its image exists; this catches any it didn't.
  lifecycle_rule {
    condition {
      age            = 1
      matches_prefix = ["test/"]
    }
    action {
      type = "Delete"
    }
  }
}

# The builder uploads and reads back its own builds. Making an image from an
# upload reads it with the caller's identity, which is the builder too.
resource "google_storage_bucket_iam_member" "builder" {
  bucket = google_storage_bucket.images.name
  role   = "roles/storage.objectUser"
  member = google_service_account.builder.member
}
