locals {
  join_token_name = "${var.name}-gcp"
}

# The Teleport resources for this workspace (the node's join token, the agent
# bot, its roles and workload identity) are created by the separate Teleport
# root (teleport/ at the repository root), from the teleport output below.
# This module only names them, since the VM's boot config has to agree.

# The agent user's Teleport identity: a bot. tbot on the VM joins as it with
# the same GCP join method as the node (the VM's Google identity, which the
# agent user itself can't reach), and gets short-lived JWT-SVIDs for one
# workload identity, which Google exchanges for the agent's service account.
# Kubernetes access comes only from agent_kubernetes.
locals {
  agent_name       = "${var.name}-agent"
  agent_token_name = "${var.name}-agent-gcp"
  # tbot's kubeconfig for agent, in its service's runtime directory.
  agent_kube_dir = "/run/devbox-agent/kube"
}
