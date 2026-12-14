# Kubernetes clusters outside this repository that join Teleport: their kube
# agent dials out to the proxy, and people and coding agents reach them only
# through Teleport.
#
# They join with the kubernetes join method, type static_jwks: the agent
# presents a service account token with the Teleport cluster's name as
# audience, and the auth service checks it against the cluster's service
# account signing keys, committed here as <cluster>-jwks.json (public keys,
# so nothing secret). That suits clusters with no public OIDC issuer, like
# homelab. Get a cluster's keys with a kubeconfig for it:
#   kubectl get --raw /openid/v1/jwks > teleport/<cluster>-jwks.json
# and refresh the file if the cluster's signing key is ever rotated. A cluster
# whose file isn't there yet gets no token.
locals {
  external_kube_clusters = {
    # pfenerty/homelab, talos-cluster/flux/apps/teleport-agent.
    homelab = {
      service_account = "teleport-agent:teleport-kube-agent"
    }
  }

  joinable_kube_clusters = {
    for name, c in local.external_kube_clusters : name => c
    if fileexists("${path.module}/${name}-jwks.json")
  }
}

resource "teleport_provision_token" "kube_agent" {
  for_each = local.joinable_kube_clusters

  version = "v2"
  metadata = {
    name = "${each.key}-kube-agent"
  }
  spec = {
    roles       = ["Kube"]
    join_method = "kubernetes"
    kubernetes = {
      type        = "static_jwks"
      static_jwks = { jwks = file("${path.module}/${each.key}-jwks.json") }
      allow       = [{ service_account = each.value.service_account }]
    }
  }
}

# You, on every joined cluster, as cluster admin. Your user carries it (see
# README.md, Users).
resource "teleport_role" "kube_admin" {
  version = "v7"
  metadata = {
    name        = "kube-admin"
    description = "Cluster admin on every Kubernetes cluster joined to Teleport"
  }
  spec = {
    allow = {
      kubernetes_labels = { "*" = ["*"] }
      kubernetes_groups = ["system:masters"]
      kubernetes_resources = [{
        kind      = "*"
        namespace = "*"
        name      = "*"
        verbs     = ["*"]
      }]
    }
  }
}
