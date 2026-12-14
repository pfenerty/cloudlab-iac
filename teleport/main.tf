# Every Teleport resource the lab needs, as code: roles, bots, workload
# identities and join tokens. Teleport's own users and second factors stay in
# Teleport (see README.md).
#
# This is a separate root because the Teleport provider needs a running
# Teleport cluster to plan against, which the main root creates. What it
# needs from the main root (the workspace VM's identity, the names its boot
# config uses) comes from that root's teleport_inputs output.
data "terraform_remote_state" "cloudlab" {
  backend = "gcs"
  config = {
    bucket = var.state_bucket
    prefix = var.state_prefix
  }
}

locals {
  workspace = data.terraform_remote_state.cloudlab.outputs.teleport_inputs.workspace
}
