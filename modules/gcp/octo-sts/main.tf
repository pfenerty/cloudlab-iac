# Octo STS (github.com/octo-sts/app): a security token service for GitHub.
# A caller presents an OIDC token (here, a Teleport JWT-SVID); Octo STS checks
# it against a trust policy in the owner's .github repository and returns a
# GitHub App installation token with that policy's permissions on its
# repositories. The App's private key never leaves KMS: Octo STS signs the
# App's JWTs with it through the KMS API.

data "google_project" "this" {
  project_id = var.project_id
}

locals {
  # Cloud Run's deterministic URL, known before the service exists. It's the
  # domain Octo STS answers on and the audience callers' tokens must carry.
  domain = "${var.name}-${data.google_project.this.number}.${var.region}.run.app"

  # NAME:TAG@DIGEST (what Renovate updates) as NAME@DIGEST: the digest alone
  # decides what runs.
  image = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.ghcr.repository_id}/${replace(var.image, "/:[^/@]+@/", "@")}"
}

resource "google_project_service" "this" {
  for_each = toset(["run.googleapis.com", "cloudkms.googleapis.com", "artifactregistry.googleapis.com"])

  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}

# Cloud Run pulls only from Google's registries, so mirror ghcr.io. Same
# project, so Cloud Run's service agent can read it without a grant.
resource "google_artifact_registry_repository" "ghcr" {
  # checkov:skip=CKV_GCP_84:A cache of public images; a customer-managed key would protect nothing
  project       = var.project_id
  location      = var.region
  repository_id = "${var.name}-ghcr"
  description   = "Pull-through mirror of ghcr.io, for the Octo STS image"
  format        = "DOCKER"
  mode          = "REMOTE_REPOSITORY"
  labels        = var.labels

  remote_repository_config {
    description = "ghcr.io"
    docker_repository {
      custom_repository {
        uri = "https://ghcr.io"
      }
    }
  }

  depends_on = [google_project_service.this]
}

# The App's private key, imported (never generated here), usable only for
# signing. KMS keys can't be deleted, only their versions destroyed.
resource "google_kms_key_ring" "this" {
  project  = var.project_id
  name     = var.name
  location = var.region

  depends_on = [google_project_service.this]
}

resource "google_kms_crypto_key" "github_app" {
  name                          = "github-app"
  key_ring                      = google_kms_key_ring.this.id
  purpose                       = "ASYMMETRIC_SIGN"
  import_only                   = true
  skip_initial_version_creation = true
  labels                        = var.labels

  version_template {
    # GitHub App JWTs are RS256.
    algorithm        = "RSA_SIGN_PKCS1_2048_SHA256"
    protection_level = "SOFTWARE"
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "google_service_account" "this" {
  project      = var.project_id
  account_id   = var.name
  display_name = "Octo STS"
  description  = "Runs Octo STS: signs GitHub App JWTs with the github-app KMS key, and nothing else"
}

resource "google_kms_crypto_key_iam_member" "signer" {
  crypto_key_id = google_kms_crypto_key.github_app.id
  role          = "roles/cloudkms.signerVerifier"
  member        = google_service_account.this.member
}

resource "google_cloud_run_v2_service" "this" {
  count = var.github_app == null ? 0 : 1

  project             = var.project_id
  name                = var.name
  location            = var.region
  ingress             = "INGRESS_TRAFFIC_ALL"
  deletion_protection = var.deletion_protection
  labels              = var.labels

  template {
    service_account = google_service_account.this.email

    scaling {
      min_instance_count = 0
      max_instance_count = 2
    }

    containers {
      image = local.image

      resources {
        limits = {
          cpu    = "1"
          memory = "512Mi"
        }
        cpu_idle = true
      }

      dynamic "env" {
        for_each = {
          STS_DOMAIN              = local.domain
          GITHUB_APP_IDS          = tostring(var.github_app.id)
          KMS_PROVIDER            = "gcp"
          KMS_KEYS                = "${google_kms_crypto_key.github_app.id}/cryptoKeyVersions/${var.github_app.key_version}"
          ORG_POLICY_REPO         = ".github"
          METRICS                 = "false"
          OCTOSTS_ALLOWED_ISSUERS = join(",", var.allowed_issuers)
          # The issuers are public; refuse to fetch discovery documents from
          # private addresses.
          OCTOSTS_OIDC_BLOCK_PRIVATE_IPS = "true"
        }
        content {
          name  = env.key
          value = env.value
        }
      }
    }
  }

  depends_on = [google_kms_crypto_key_iam_member.signer]
}

# The exchange endpoint is public by design: a caller's OIDC token is its
# authentication, checked against the trust policies.
resource "google_cloud_run_v2_service_iam_member" "public" {
  count = length(google_cloud_run_v2_service.this)

  project  = var.project_id
  location = var.region
  name     = google_cloud_run_v2_service.this[0].name
  role     = "roles/run.invoker"
  member   = "allUsers"
}
