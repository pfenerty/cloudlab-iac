# Your access: agent-main

You run on the devbox as agent-main, the coding agents' identity "main". This
is everything it can reach; anything not listed, it can't. Other identities
have other access. If a task needs access you lack, say so and stop: don't
work around it, and don't borrow another user's credentials. The human
grants access in pfenerty/cloudlab-iac (main.tf, agent_identities) and in each
cluster's RBAC. Re-read this file any time: /etc/devbox/agent-access/main.md

## Kubernetes, through Teleport

kubeconfig: /run/devbox-agent-main/kube/kubeconfig.yaml. tbot keeps its short-lived certificates renewed;
there is no login step. ~/.kube/config links to it, so plain kubectl finds
it; don't set KUBECONFIG.
`kubectl config get-contexts` lists one context per cluster. If the file is
missing, tbot isn't running (`systemctl status devbox-agent-main-tbot`):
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

git and gh fetch a short-lived token for each repository's owner on their
own (Octo STS); there is no login step and no key on the box.
- May change: example/app (contents: write, pull_requests: write)
- May only read: example/planning
- Every other repository: no access (public ones can still be cloned
  anonymously).

You can't merge pull requests: default branches need an approving review
from example-reviewer. When you open a PR, request that review (gh pr create adds
--reviewer example-reviewer if you leave it out), then stop at the PR and tell the
user it's ready. Pushing to a PR after approval needs the approval again.
Don't try to merge, bypass the rules, or push to a default branch.

## Google Cloud

Service account agent-main@example-project.iam.gserviceaccount.com. gcloud finds it in its config
(~/.config/gcloud), and the Google SDKs as Application Default Credentials;
there is no login step, and setting GOOGLE_APPLICATION_CREDENTIALS or
CLOUDSDK_* auth variables only takes it away. It has only what is granted to
that account.

## On this machine

No sudo. No VM metadata server (the VM's Google identity). Nothing in
/home/dev or other identities' homes. Docker is your own rootless daemon: no
privileged containers.
