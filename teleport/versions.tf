terraform {
  required_version = ">= 1.10"

  required_providers {
    teleport = {
      source  = "terraform.releases.teleport.dev/gravitational/teleport"
      version = "~> 18.11"
    }
  }

  # Its own state, next to the main root's in the same bucket. The prefix is
  # fixed here so this root can never be pointed at the main root's state; the
  # bucket comes from a gitignored backend.hcl holding only `bucket = "..."`:
  #   tofu init -backend-config=backend.hcl
  backend "gcs" {
    prefix = "teleport"
  }
}

# Credentials come from the environment, from a 1-hour bot that tctl creates
# with your own Teleport login (see README.md):
#   tsh login --proxy=teleport.pfenerty.dev && eval "$(tctl terraform env)"
provider "teleport" {}
