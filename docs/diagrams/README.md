# Diagrams

Diagrams of the cloud lab: the GCP environment at the root `main.tf`, its
coding-agent identities, and how they reach homelab, GitHub and Google Cloud.
They're written in [D2](https://d2lang.com) and rendered to SVG in `out/`.

| Diagram | Kind | What it answers |
|---|---|---|
| [01 Overview](out/01-overview.svg) | architecture | What runs where, and why nothing accepts inbound traffic but Teleport |
| [02 Agent identities](out/02-agent-identities.svg) | credential chain | How one VM yields separate, isolated agent identities |
| [03 Access matrix](out/03-access-matrix.svg) | table | What each identity (and the image builder) may do in Kubernetes, GitHub and Google Cloud |
| [10 GitHub token](out/10-flow-github-token.svg) | sequence | How an agent pushes without a key on the VM (Octo STS) |
| [11 Kubernetes](out/11-flow-kubernetes.svg) | sequence | How kubectl reaches homelab, and where it's refused |
| [12 Google Cloud](out/12-flow-google.svg) | sequence | Workload identity federation from a Teleport JWT-SVID |
| [13 Devbox lifecycle](out/13-flow-devbox-lifecycle.svg) | sequence | The image build, `devbox up --repo`, boot order, idle power-off |
| [14 Agent changes](out/14-flow-agent-change.svg) | sequence | PR, CI, human merge, Flux apply |

![Overview](out/01-overview.svg)

![Agent identities](out/02-agent-identities.svg)

![Access matrix](out/03-access-matrix.svg)

![GitHub token flow](out/10-flow-github-token.svg)

![Kubernetes flow](out/11-flow-kubernetes.svg)

![Google Cloud flow](out/12-flow-google.svg)

![Devbox lifecycle](out/13-flow-devbox-lifecycle.svg)

![How an agent's change lands](out/14-flow-agent-change.svg)

## Editing

- `src/*.d2`: one file per diagram. Each starts with `...@../theme`.
- `theme.d2`: palette, layout engine and the classes: `node` (an icon with
  a label), `card`, `grant`, `deny`, the boundaries `gcp`, `zone`, `inner`,
  `external` and `home`, the edges `flow`, `support`, `verify` and `blocked`,
  and for sequence diagrams `actor`, `actor-gcp`, `actor-home`, `phase` and
  `seqnote`.
- `icons/`: recolored to the theme's palette. Reference them as
  `../icons/<name>.svg`.

Keep the diagrams true to the code. When an identity, a grant or the boot
order changes (`agent_identities` in `main.tf`, `modules/gcp/workspace`,
homelab's RBAC), update the diagram in the same PR.

```bash
docs/diagrams/render.sh                    # all diagrams
docs/diagrams/render.sh 11-flow-kubernetes # one
WATCH=1 docs/diagrams/render.sh 01-overview  # live preview in a browser
```

`render.sh` uses `d2` from `PATH`, or else runs it through Nix. It writes
an SVG (committed) and a 2x PNG (ignored) per diagram. The SVGs embed their
icons and fonts.

## Licenses

- Font: [Commit Mono](https://commitmono.com), SIL Open Font License
  (`fonts/OFL-CommitMono.txt`).
- Google Cloud product icons: Google's
  [architecture diagram icons](https://cloud.google.com/icons), for use in
  diagrams of Google Cloud.
- Generic icons: [Lucide](https://lucide.dev), ISC license.
- Brand icons: [Simple Icons](https://simpleicons.org), CC0. The trademarks
  remain their owners'.
