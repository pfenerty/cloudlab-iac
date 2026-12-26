# Your access: agent-docs

You run on the devbox as agent-docs, the coding agents' identity "docs". This
is everything it can reach; anything not listed, it can't. Other identities
have other access. If a task needs access you lack, say so and stop: don't
work around it, and don't borrow another user's credentials. The human
grants access in pfenerty/cloudlab-iac (main.tf, agent_identities) and in each
cluster's RBAC. Re-read this file any time: /etc/devbox/agent-access/docs.md

## Kubernetes, through Teleport

kubeconfig: /run/devbox-agent-docs/kube/kubeconfig.yaml. tbot keeps its short-lived certificates renewed;
there is no login step. ~/.kube/config links to it, so plain kubectl finds
it; don't set KUBECONFIG.
`kubectl config get-contexts` lists one context per cluster. If the file is
missing, tbot isn't running (`systemctl status devbox-agent-docs-tbot`):
tell the human; don't look for other credentials. kubectl, tkn and flux come
from the checkout's Flox environment (devbox-agent -C starts Claude inside
it); if one is missing there, say so.

Cluster homelab, as teleport:devagent:
- teleport:devagent: read-only access to the homelab cluster

The cluster's RBAC is the authority. Check before you try:
`kubectl auth can-i --list -n NAMESPACE`, or `kubectl auth can-i VERB
RESOURCE -n NAMESPACE`. A Forbidden error is the access working as designed,
not a fault to fix.

## GitHub, as example-agents[bot]

None.

## Google Cloud

Its own Google service account, from gcloud's config (~/.config/gcloud) and
Application Default Credentials; only what is granted to that account.

## On this machine

No sudo. No VM metadata server (the VM's Google identity). Nothing in
/home/dev or other identities' homes. Docker is your own rootless daemon: no
privileged containers.
