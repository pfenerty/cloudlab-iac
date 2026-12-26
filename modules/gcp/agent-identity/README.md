# modules/gcp/agent-identity

A Google Cloud identity for each of the coding agents' identities on the dev
workspace (`ci-debug`, `homelab`, ...), with no key anywhere.

```
tbot for <name> (root, on the VM) --GCP join--> Teleport: bot devbox-agent-<name>
Teleport --JWT-SVID, sub spiffe://<cluster>/devbox/agent/<name>--> /run/devbox-agent-<name>/creds/jwt_svid (agent-<name> only)
gcloud / SDK as agent-<name> --JWT--> Google STS (this pool trusts Teleport's issuer)
                             --federated token--> IAM Credentials: act as devbox-agent-<name>@
```

## What it builds

- A workload identity pool and OIDC provider, both `teleport`. The provider
  trusts `https://<cluster>/workload-identity`, Teleport's issuer, whose
  discovery document and keys the proxy serves publicly. It maps `sub`, the
  SPIFFE ID, to `google.subject`, and accepts only IDs in the cluster's trust
  domain.
- Per identity (`identities`), a service account `devbox-agent-<name>@`,
  which exactly one principal may impersonate: that identity's SPIFFE ID,
  `<spiffe_prefix>/<name>`.
- Per identity, a credential configuration (`identities[name].credential_config`),
  which the workspace writes to `/etc/devbox/agent-<name>-gcp-credentials.json`
  and points that user's gcloud and SDKs at. It isn't secret.
- Secret Manager secrets for the agent identities (`var.secrets`; by default
  `agent-anthropic-api-key` and `agent-claude-oauth-token`), each readable by
  the identities its `readers` list and nobody else. Terraform creates the
  containers and the grants. The root lists every identity as a reader of
  the Claude credential in use (`agent_claude_auth`), and none of the other.
  You add each value with `gcloud secrets versions add`, so values never touch
  state.
- Optionally (`dev`), the same for the person on the workspace: a service
  account `devbox-dev@`, impersonable only by `spiffe://<cluster>/devbox/dev`,
  and its credential configuration (the `dev` output), which the workspace
  points the dev user's gcloud and SDKs at. Its JWT comes from its own tbot
  and bot (`devbox-dev`), so it never reads an agent's, or they its. The root
  grants it read access only (Viewer, and the state bucket's objects), so
  dev can plan but not apply from the box.
- STS, IAM, IAM Credentials and Secret Manager enabled on the project.

The Teleport half: each identity's bot, its roles, its workload identity and
its GCP join token are resources in the Teleport root
([`teleport/`](../../teleport)), named by `modules/gcp/workspace`, which also
runs a tbot per identity on the VM.

## Granting access

An identity's service account has no access of its own. Grant it what that
identity may do, against `identities[name].service_account_member`. Google's
audit logs name the service account, and the token exchange names the SPIFFE
ID.

## Revoking an identity

Any one of these is enough:

- Remove the identity from `agent_identities` and apply both roots; in a
  hurry, `tctl rm bot/devbox-agent-<name>`: no new JWTs.
- Remove the `roles/iam.workloadIdentityUser` grant, or disable the
  provider: Google refuses the exchange.
- Disable the service account.

Tokens already issued last up to an hour.

A deleted pool or provider blocks its ID for 30 days.
