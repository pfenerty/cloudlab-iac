# These resources were first created by hand with `tctl create -f`. The first
# apply of this root adopts them instead of failing on "already exists".
# Delete this file after that apply: an import block whose object is already
# in state does nothing, but it fails once its resource is renamed or removed.
#
# The single agent's resources from before identities (role devbox-agent and
# devbox-agent-kube-homelab, bot devbox-agent, workload identity devbox-agent,
# token devbox-agent-gcp) aren't adopted: each identity has its own, named
# devbox-agent-<identity>. Remove the old ones by hand after the first apply
# (README.md, First apply).
import {
  to = teleport_provision_token.workspace_node
  id = local.workspace.node_token_name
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
