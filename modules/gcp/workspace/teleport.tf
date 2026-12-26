locals {
  join_token_name = "${var.name}-gcp"
}

# The Teleport resources for this workspace (the node's join token, and each
# agent identity's bot, roles, workload identity and join token) are created
# by the separate Teleport root (teleport/ at the repository root), from the
# teleport output. This module only names them, since the VM's boot config
# has to agree.
#
# Each agent identity's Teleport side is a bot of its own. Its tbot on the VM
# (root, one unit per identity) joins as it with the same GCP join method as
# the node: the VM's Google identity, which agent users can't reach. It keeps
# short-lived credentials for that identity in /run/devbox-agent-<name>,
# readable by agent-<name> alone: a JWT-SVID that Google exchanges for the
# identity's service account, and a kubeconfig if it has Kubernetes access.
# Separate bots keep the identities apart in Teleport too: each holds only its
# own roles, and the audit log names it.
locals {
  # Each identity's Kubernetes groups per cluster: the groups every identity
  # gets (agent_kubernetes_base), then its own.
  agent_kubernetes = {
    for name, i in var.agent_identities : name => {
      for c in distinct(concat(keys(var.agent_kubernetes_base), keys(i.kubernetes))) :
      c => distinct(concat(lookup(var.agent_kubernetes_base, c, []), lookup(i.kubernetes, c, [])))
    }
  }

  agents = {
    for name, i in var.agent_identities : name => {
      user       = "agent-${name}"
      uid        = i.uid
      home       = "/home/agent-${name}"
      bot_name   = "${var.name}-agent-${name}"
      token_name = "${var.name}-agent-${name}-gcp"
      run_dir    = "/run/devbox-agent-${name}"
      kube_dir   = "/run/devbox-agent-${name}/kube"
      kubeconfig = length(local.agent_kubernetes[name]) > 0 ? "/run/devbox-agent-${name}/kube/kubeconfig.yaml" : ""
      kubernetes = local.agent_kubernetes[name]
      repos      = i.repos
      # OWNER/REPO => the Octo STS policy whose token covers it.
      github_policies = merge([
        for owner, g in i.github : merge(
          { for r in g.repositories : lower("${owner}/${r}") => name },
          { for r in g.read : lower("${owner}/${r}") => "${name}-read" },
        )
      ]...)
      spiffe_path = var.agent_identity.identities[name].spiffe_path
      jwt_path    = var.agent_identity.identities[name].jwt_path
    }
  }

  # The person's identity (dev), like an agent's but with no GitHub or
  # Kubernetes: its own tbot and bot, and a Google service account.
  dev_identity = var.agent_identity.dev == null ? null : {
    bot_name    = "${var.name}-dev"
    token_name  = "${var.name}-dev-gcp"
    spiffe_path = var.agent_identity.dev.spiffe_path
    jwt_path    = var.agent_identity.dev.jwt_path
  }
}
