# The dev workspace (modules/gcp/workspace): its node, and the coding agents'
# bot. Both join with the GCP join method, admitted by the VM's own Google
# identity (this project, this zone, this service account), so nothing secret
# is stored on the VM. A GCP join token isn't a secret either: it names who
# may join, and the proof is the identity token Google signs.
locals {
  workspace_gcp_allow = [{
    project_ids      = [local.workspace.project_id]
    locations        = [local.workspace.zone]
    service_accounts = [local.workspace.service_account]
  }]

  # One role per cluster, since a role's kubernetes_groups apply to every
  # cluster it matches. Clusters are matched by their kube agent's label
  # cluster=<name>. Teleport passes requests through as the given groups, and
  # the cluster's own RBAC limits what they can do.
  agent_kube_roles = {
    for cluster, groups in local.workspace.agent_kubernetes :
    cluster => { name = "${local.workspace.agent_name}-kube-${cluster}", groups = groups }
  }
}

resource "teleport_provision_token" "workspace_node" {
  version = "v2"
  metadata = {
    name = local.workspace.node_token_name
  }
  spec = {
    roles       = ["Node"]
    join_method = "gcp"
    gcp         = { allow = local.workspace_gcp_allow }
  }
}

# The agent user's Teleport identity: a bot that can fetch its workload
# identity and nothing else (no logins, no nodes). tbot on the VM joins as it
# and gets short-lived JWT-SVIDs, which Google exchanges for the agent's
# service account.
resource "teleport_role" "agent" {
  version = "v7"
  metadata = {
    name        = local.workspace.agent_name
    description = "Coding agents on the dev workspace: their workload identity only"
  }
  spec = {
    allow = {
      workload_identity_labels = { workload = [local.workspace.agent_name] }
      rules = [{
        resources = ["workload_identity"]
        verbs     = ["list", "read"]
      }]
    }
  }
}

resource "teleport_role" "agent_kube" {
  for_each = local.agent_kube_roles

  version = "v7"
  metadata = {
    name        = each.value.name
    description = "Coding agents on the dev workspace: Kubernetes cluster ${each.key} as ${join(", ", each.value.groups)}"
  }
  spec = {
    allow = {
      kubernetes_labels = { cluster = [each.key] }
      kubernetes_groups = each.value.groups
      kubernetes_resources = [{
        kind      = "*"
        namespace = "*"
        name      = "*"
        verbs     = ["*"]
      }]
    }
  }
}

resource "teleport_workload_identity" "agent" {
  version = "v1"
  metadata = {
    name   = local.workspace.agent_name
    labels = { workload = local.workspace.agent_name }
  }
  spec = {
    spiffe = { id = local.workspace.agent_spiffe_id }
  }
}

resource "teleport_bot" "agent" {
  version = "v1"
  metadata = {
    name = local.workspace.agent_name
  }
  spec = {
    roles = concat([teleport_role.agent.metadata.name], [for r in teleport_role.agent_kube : r.metadata.name])
  }
}

resource "teleport_provision_token" "agent" {
  version = "v2"
  metadata = {
    name = local.workspace.agent_token_name
  }
  spec = {
    roles       = ["Bot"]
    bot_name    = teleport_bot.agent.metadata.name
    join_method = "gcp"
    gcp         = { allow = local.workspace_gcp_allow }
  }
}
