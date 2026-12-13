# Kubernetes clusters outside this repository that join Teleport: their kube
# agent dials out to the proxy, and people and coding agents reach them only
# through Teleport.
#
# They join with the kubernetes join method, type static_jwks: the agent
# presents a service account token with the Teleport cluster's name as
# audience, and the auth service checks it against the cluster's service
# account signing keys, committed under teleport/ (public keys, so nothing
# secret). That suits clusters with no public OIDC issuer, like homelab. Get a
# cluster's keys with a kubeconfig for it:
#   kubectl get --raw /openid/v1/jwks > teleport/<cluster>-jwks.json
# and refresh the file if the cluster's signing key is ever rotated. A cluster
# whose file isn't there yet gets no token.
#
# Applied to Teleport, not Google Cloud:
#   tofu output -raw teleport_kube_resources | tctl create -f
locals {
  external_kube_clusters = {
    # pfenerty/homelab, talos-cluster/flux/apps/teleport-agent.
    homelab = {
      service_account = "teleport-agent:teleport-kube-agent"
    }
  }

  kube_join_tokens = [
    for name, c in local.external_kube_clusters : yamlencode({
      kind     = "token"
      version  = "v2"
      metadata = { name = "${name}-kube-agent" }
      spec = {
        roles       = ["Kube"]
        join_method = "kubernetes"
        kubernetes = {
          type        = "static_jwks"
          static_jwks = { jwks = file("${path.root}/teleport/${name}-jwks.json") }
          allow       = [{ service_account = c.service_account }]
        }
      }
    }) if fileexists("${path.root}/teleport/${name}-jwks.json")
  ]

  # You, on every joined cluster, as cluster admin. Add it to your user:
  #   tctl users update <you> --set-roles editor,access,kube-admin
  kube_admin_role = yamlencode({
    kind    = "role"
    version = "v7"
    metadata = {
      name        = "kube-admin"
      description = "Cluster admin on every Kubernetes cluster joined to Teleport"
    }
    spec = {
      allow = {
        kubernetes_labels = { "*" = "*" }
        kubernetes_groups = ["system:masters"]
        kubernetes_resources = [{
          kind      = "*"
          namespace = "*"
          name      = "*"
          verbs     = ["*"]
        }]
      }
    }
  })
}
