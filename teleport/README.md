# teleport/: Teleport's resources, as code

A second OpenTofu root, for what lives inside the Teleport cluster rather than
in Google Cloud: roles, bots, workload identities and join tokens. It uses the
[Teleport Terraform provider](https://goteleport.com/docs/reference/infrastructure-as-code/terraform-provider/).

It's separate from the main root because the provider plans against a running
Teleport cluster, which the main root creates. It reads what it needs from the
main root's `teleport_inputs` output (remote state), so apply the main root
first, then this one.

| File | What |
|---|---|
| `workspace.tf` | The dev workspace's node join token, and each agent identity's bot, roles, workload identity and bot join token (`modules/gcp/workspace` names them) |
| `kube.tf` | Join tokens for Kubernetes clusters outside this repo (static_jwks), and the `kube-admin` role |
| `<cluster>-jwks.json` | Those clusters' service account signing keys. Public keys only |
| `imports.tf` | Adopts the resources first made with `tctl create -f`. Delete it after the first apply |

## Apply

```sh
flox activate                              # tofu, tsh and tctl
tsh login --proxy=teleport.pfenerty.dev
eval "$(tctl terraform env)"               # a 1-hour bot with the terraform-provider role
tofu init -backend-config=backend.hcl
tofu plan -out=tfplan && tofu apply tfplan
```

`tctl terraform env` creates a temporary bot from your own login and exports
its credentials (and the proxy address) into this shell only. Run it again
after an hour. Nothing long-lived is stored.

Two gitignored files, made once:

- `backend.hcl`: `bucket = "<the bucket in ../backend.hcl>"`. The state
  prefix (`teleport`) is fixed in `versions.tf`, so this root can't be pointed
  at the main root's state by mistake.
- `terraform.tfvars`: `state_bucket = "<the same bucket>"`, for reading the
  main root's outputs.

## First apply

`imports.tf` adopts what was made with `tctl create -f` before this root
existed. Plan first: it should show those imports, plus the agent identities'
resources as new. Then apply, delete `imports.tf`, and remove the single
agent's resources from before identities, which nothing manages now:

```sh
tctl rm bot/devbox-agent
tctl rm token/devbox-agent-gcp
tctl rm workload_identity/devbox-agent
tctl rm role/devbox-agent-kube-homelab
tctl rm role/devbox-agent
```

## Users

People stay in Teleport: their passwords and second factors aren't
configuration. Give yourself the roles once:

```sh
tctl users update <you> --set-roles editor,access,kube-admin --set-logins <you>,dev
```

The `access` role needs the `dev` login for the workspace node.
