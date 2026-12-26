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

  agents = local.workspace.agents

  # One role per identity and cluster, since a role's kubernetes_groups apply
  # to every cluster it matches. Clusters are matched by their kube agent's
  # label cluster=<name>. Teleport passes requests through as the given
  # groups, and the cluster's own RBAC limits what they can do.
  agent_kube_roles = merge([
    for name, a in local.agents : {
      for cluster, groups in a.kubernetes : "${name}/${cluster}" => {
        identity = name
        cluster  = cluster
        name     = "${a.bot_name}-kube-${cluster}"
        groups   = groups
      }
    }
  ]...)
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

# Each agent identity's Teleport side: a bot that can fetch its own workload
# identity and nothing else (no logins, no nodes), plus a role per Kubernetes
# cluster it reaches. Its tbot on the VM joins as it and gets short-lived
# JWT-SVIDs, which Google exchanges for the identity's service account.
resource "teleport_role" "agent" {
  for_each = local.agents

  version = "v7"
  metadata = {
    name        = each.value.bot_name
    description = "Coding agents on the dev workspace, identity ${each.key}: its workload identity only"
  }
  spec = {
    allow = {
      workload_identity_labels = { workload = [each.value.bot_name] }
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
    description = "Coding agents on the dev workspace, identity ${each.value.identity}: Kubernetes cluster ${each.value.cluster} as ${join(", ", each.value.groups)}"
  }
  spec = {
    allow = {
      kubernetes_labels = { cluster = [each.value.cluster] }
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
  for_each = local.agents

  version = "v1"
  metadata = {
    name   = each.value.bot_name
    labels = { workload = each.value.bot_name }
  }
  spec = {
    spiffe = { id = each.value.spiffe_path }
  }
}

resource "teleport_bot" "agent" {
  for_each = local.agents

  version = "v1"
  metadata = {
    name = each.value.bot_name
  }
  spec = {
    roles = concat(
      [teleport_role.agent[each.key].metadata.name],
      [for k, r in teleport_role.agent_kube : r.metadata.name if local.agent_kube_roles[k].identity == each.key],
    )
  }
}

resource "teleport_provision_token" "agent" {
  for_each = local.agents

  version = "v2"
  metadata = {
    name = each.value.token_name
  }
  spec = {
    roles       = ["Bot"]
    bot_name    = teleport_bot.agent[each.key].metadata.name
    join_method = "gcp"
    gcp         = { allow = local.workspace_gcp_allow }
  }
}

# Root on the workspace, for people: the devbox-admin login, which has sudo
# (dev has none, modules/gcp/workspace). Only this role grants it, and it
# needs per-session MFA, so every root session takes a fresh second factor
# and is recorded. Roles that grant the dev login don't need MFA, so
# `tsh ssh dev@devbox` and Rex over ssh://devbox stay as they are: Teleport
# asks for MFA per role that grants the login. Give it to your user
# (README.md, Users).
resource "teleport_role" "workspace_admin" {
  version = "v7"
  metadata = {
    name        = "devbox-admin"
    description = "Root on the dev workspace (login ${local.workspace.admin_login}), with per-session MFA"
  }

  spec = {
    options = {
      # 1 is SESSION: an MFA check for each session.
      require_session_mfa = 1
    }
    allow = {
      logins = [local.workspace.admin_login]
      # The persistent workspace's node (modules/gcp/workspace,
      # teleport.yaml.tftpl), not scratch VMs.
      node_labels = {
        env  = ["dev"]
        kind = ["persistent"]
      }
    }
  }
}

# The person's identity on the workspace (its dev user), like an agent's: a
# bot that can fetch its own workload identity and nothing else, joined by
# its own tbot on the VM. Google exchanges its JWT-SVIDs for devbox-dev@.
# Absent until the main root's workspace output has it.
locals {
  workspace_dev = { for k, d in { dev = try(local.workspace.dev, null) } : k => d if d != null }
}

resource "teleport_role" "dev" {
  for_each = local.workspace_dev

  version = "v7"
  metadata = {
    name        = each.value.bot_name
    description = "You on the dev workspace (its dev user): your workload identity only"
  }
  spec = {
    allow = {
      workload_identity_labels = { workload = [each.value.bot_name] }
      rules = [{
        resources = ["workload_identity"]
        verbs     = ["list", "read"]
      }]
    }
  }
}

resource "teleport_workload_identity" "dev" {
  for_each = local.workspace_dev

  version = "v1"
  metadata = {
    name   = each.value.bot_name
    labels = { workload = each.value.bot_name }
  }
  spec = {
    spiffe = { id = each.value.spiffe_path }
  }
}

resource "teleport_bot" "dev" {
  for_each = local.workspace_dev

  version = "v1"
  metadata = {
    name = each.value.bot_name
  }
  spec = {
    roles = [teleport_role.dev[each.key].metadata.name]
  }
}

resource "teleport_provision_token" "dev" {
  for_each = local.workspace_dev

  version = "v2"
  metadata = {
    name = each.value.token_name
  }
  spec = {
    roles       = ["Bot"]
    bot_name    = teleport_bot.dev[each.key].metadata.name
    join_method = "gcp"
    gcp         = { allow = local.workspace_gcp_allow }
  }
}
