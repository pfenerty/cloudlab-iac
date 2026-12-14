# These resources were first created by hand with `tctl create -f`. The first
# apply of this root adopts them instead of failing on "already exists".
# Delete this file after that apply: an import block whose object is already
# in state does nothing, but it fails once its resource is renamed or removed.
import {
  to = teleport_provision_token.workspace_node
  id = local.workspace.node_token_name
}

import {
  to = teleport_role.agent
  id = local.workspace.agent_name
}

import {
  for_each = local.agent_kube_roles
  to       = teleport_role.agent_kube[each.key]
  id       = each.value.name
}

import {
  to = teleport_workload_identity.agent
  id = local.workspace.agent_name
}

import {
  to = teleport_bot.agent
  id = local.workspace.agent_name
}

import {
  to = teleport_provision_token.agent
  id = local.workspace.agent_token_name
}

import {
  for_each = local.joinable_kube_clusters
  to       = teleport_provision_token.kube_agent[each.key]
  id       = "${each.key}-kube-agent"
}

import {
  to = teleport_role.kube_admin
  id = "kube-admin"
}
