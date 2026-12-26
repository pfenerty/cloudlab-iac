# cloudlab-iac

Infrastructure as code for my cloud lab: reusable OpenTofu modules, and the
live environment built from them. The lab is moving from AWS to Google Cloud
(project `pfenerty-cloudlab`, `us-central1`): Teleport and the dev workspace
first, clusters later.

* **[`main.tf`](main.tf)** at the root is the live environment, what actually runs in the
  account. It only calls modules under `modules/`.
* **[`modules/`](modules)** are reusable on their own, each with a README that explains
  its design.
* **[`examples/`](examples)** show each module in isolation, with local state.

## What runs

| Piece | Module | Status |
|-------|--------|--------|
| Teleport, the single front door: SSH, Kubernetes and app access, with recording and audit | [`modules/gcp/teleport`](modules/gcp/teleport) | Live (GCP) |
| Cloud dev workspace: ephemeral spot Arm VM reached only through Teleport (`scripts/devbox`) | [`modules/gcp/workspace`](modules/gcp/workspace) | Live (GCP) |
| Coding agents' own Google Cloud identity, vouched for by Teleport (no keys) | [`modules/gcp/agent-identity`](modules/gcp/agent-identity) | Live (GCP) |
| GitHub tokens for Teleport-issued identities: Octo STS on Cloud Run, the App key in KMS | [`modules/gcp/octo-sts`](modules/gcp/octo-sts) | Being set up |
| Talos Kubernetes clusters, bootstrapped into Flux | [`modules/talos-cluster`](modules/talos-cluster) | AWS, to be migrated |

Nothing accepts inbound connections except the Teleport proxy on 443.
Clusters and the workspace dial out to it. The one other way in is the dev
workspace's Rex server on your tailnet, for Rex on iPhone: it reaches the
unprivileged `dev` user only, and root on the box takes Teleport and MFA
([details](modules/gcp/workspace#the-tailnet-is-a-second-front-door)).

## Modules

| Module | What |
|--------|------|
| [`modules/talos-cluster`](modules/talos-cluster) | A Talos cluster in AWS, bootstrapped into Flux in one apply. Wraps `cluster` and `bootstrap` |
| [`modules/cluster`](modules/cluster) | VPC, load balancer, ASGs, Talos machine config and bootstrap |
| [`modules/bootstrap`](modules/bootstrap) | Cilium, health gate, Flux, OIDC/IRSA, the AWS side of the add-ons |
| [`modules/network`](modules/network) | VPC and public subnets |
| [`modules/runner`](modules/runner) | Fargate OpenTofu runner for clusters whose APIs are private |
| [`modules/teleport`](modules/teleport) | Self-hosted Teleport Community Edition on one disposable instance (AWS) |
| [`modules/gcp/teleport`](modules/gcp/teleport) | The same, on Google Cloud: Compute Engine, Firestore, Cloud Storage |
| [`modules/gcp/workspace`](modules/gcp/workspace) | Cloud dev workspace: spot Arm VM from a template, persistent data disk, Teleport GCP join, idle power-off, a separate agent user |
| [`modules/gcp/agent-identity`](modules/gcp/agent-identity) | Workload identity federation from Teleport JWT-SVIDs to a service account for coding agents |
| [`modules/gcp/octo-sts`](modules/gcp/octo-sts) | Self-hosted Octo STS: GitHub App installation tokens for OIDC tokens that match a trust policy |

The Flux repository the clusters sync is
[pfenerty/talos-aws-gitops](https://github.com/pfenerty/talos-aws-gitops).

## Applying the live environment

State is in a Cloud Storage bucket. Its settings and secrets stay out of git,
because this repository is public:

```sh
# backend.hcl (gitignored)
bucket = "<project>-tfstate"
prefix = "cloudlab"

# terraform.tfvars (gitignored)
acme_email = "you@example.com"
```

```sh
gcloud auth application-default login   # credentials for OpenTofu
flox activate
tofu init -backend-config=backend.hcl
tofu plan -out=tfplan && tofu apply tfplan
```

Teleport's own resources (roles, bots, workload identities, join tokens) are a
second root, [`teleport/`](teleport), applied after this one with your Teleport
login. See its README.

DNS for `pfenerty.dev` is on Cloudflare. `teleport.pfenerty.dev` and
`*.teleport.pfenerty.dev` are DNS-only (grey-cloud) A records pointing at the
`teleport_public_ip` output.
The host shell for administration is the `teleport_ssh` output (SSH over IAP). Cloudflare's proxy would break Teleport's TLS
multiplexing and its Let's Encrypt challenge. First login is in
[`modules/gcp/teleport`](modules/gcp/teleport#first-login).

## License

MIT
