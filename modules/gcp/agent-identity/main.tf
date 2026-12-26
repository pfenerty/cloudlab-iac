# A Google Cloud identity for coding agents, with no key anywhere.
#
# Teleport issues each agent identity a short-lived JWT (a SPIFFE JWT-SVID,
# through tbot on the dev workspace). Google trusts Teleport as an OIDC issuer
# through a Workload Identity pool, exchanges that JWT for a federated token,
# and lets exactly that SPIFFE ID impersonate the identity's own service
# account. So each identity acts in Google Cloud as itself, never as the VM
# (devbox@), a person or another identity, and its access ends when Teleport
# stops issuing it JWTs.

# STS does the token exchange; IAM Credentials mints the service account's
# tokens. Left on if this module is ever destroyed.
resource "google_project_service" "this" {
  for_each = toset(["sts.googleapis.com", "iamcredentials.googleapis.com", "iam.googleapis.com"])

  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}

# A deleted pool or provider lingers for 30 days and blocks its ID from reuse.
resource "google_iam_workload_identity_pool" "teleport" {
  project                   = var.project_id
  workload_identity_pool_id = var.pool_id
  display_name              = "Teleport"
  description               = "Workloads that Teleport (${var.teleport_cluster_name}) vouches for with JWT-SVIDs"

  depends_on = [google_project_service.this]
}

resource "google_iam_workload_identity_pool_provider" "teleport" {
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.teleport.workload_identity_pool_id
  workload_identity_pool_provider_id = var.pool_id
  display_name                       = "Teleport workload identity"

  # The JWT's subject is the SPIFFE ID, which IAM grants below name.
  attribute_mapping = {
    "google.subject" = "assertion.sub"
  }
  # Only IDs in this cluster's trust domain are accepted at all.
  attribute_condition = "assertion.sub.startsWith(\"spiffe://${var.teleport_cluster_name}/\")"

  # No allowed_audiences: the JWT's audience must then be this provider's own
  # full name (jwt_audience below), which is what tbot asks Teleport for.
  oidc {
    issuer_uri = "https://${var.teleport_cluster_name}/workload-identity"
  }
}

# One service account per agent identity, each impersonable by exactly one
# principal: that identity's SPIFFE ID.
resource "google_service_account" "agent" {
  for_each = local.identities

  project      = var.project_id
  account_id   = each.value.account_id
  display_name = "Coding agents on the dev workspace: ${each.key}"
  description  = "Impersonated only by ${each.value.spiffe_id}, through the Teleport workload identity pool"
}

resource "google_service_account_iam_member" "agent_federation" {
  for_each = local.identities

  service_account_id = google_service_account.agent[each.key].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.teleport.name}/subject/${each.value.spiffe_id}"
}

locals {
  provider_name = google_iam_workload_identity_pool_provider.teleport.name

  identities = {
    for name in var.identities : name => {
      account_id  = "${var.name}-${name}"
      spiffe_path = "${var.spiffe_prefix}/${name}"
      spiffe_id   = "spiffe://${var.teleport_cluster_name}${var.spiffe_prefix}/${name}"
      jwt_path    = format(var.jwt_path_format, name)
    }
  }

  # Per identity, a credential configuration, as `gcloud iam
  # workload-identity-pools create-cred-config` writes it. Not a secret: it
  # says where to find the JWT and what to exchange it for. gcloud and every
  # Google SDK read it.
  credential_configs = {
    for name, i in local.identities : name => jsonencode({
      universe_domain                   = "googleapis.com"
      type                              = "external_account"
      audience                          = "//iam.googleapis.com/${local.provider_name}"
      subject_token_type                = "urn:ietf:params:oauth:token-type:jwt"
      token_url                         = "https://sts.googleapis.com/v1/token"
      service_account_impersonation_url = "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/${google_service_account.agent[name].email}:generateAccessToken"
      credential_source = {
        file   = i.jwt_path
        format = { type = "text" }
      }
    })
  }
}

# Secrets only agents may read: the containers, here; the values, never.
# Each value is added by hand (gcloud secrets versions add ... --data-file=-),
# so it never reaches Terraform state. Each secret is readable by the service
# accounts of its readers alone, through their federated identities; nothing
# else is granted access.
resource "google_project_service" "secretmanager" {
  project            = var.project_id
  service            = "secretmanager.googleapis.com"
  disable_on_destroy = false
}

resource "google_secret_manager_secret" "agent" {
  for_each = var.secrets

  project   = var.project_id
  secret_id = each.key
  labels    = { purpose = "devbox-agent" }
  annotations = {
    description = each.value.description
  }

  replication {
    auto {}
  }

  depends_on = [google_project_service.secretmanager]
}

resource "google_secret_manager_secret_iam_member" "agent" {
  for_each = {
    for g in flatten([
      for id, s in var.secrets : [for r in distinct(s.readers) : { secret = id, identity = r }]
    ]) : "${g.secret}/${g.identity}" => g
  }

  project   = var.project_id
  secret_id = google_secret_manager_secret.agent[each.value.secret].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = google_service_account.agent[each.value.identity].member
}
