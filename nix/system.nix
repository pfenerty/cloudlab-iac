# The devbox's own configuration, on any architecture: its people and
# agents, their identities and limits, Teleport, the tools and sessions.
# host.nix makes it the aarch64 GCE image (adding what only that image
# has: GCE's disks, Flox, Rex, the image's extra paths); the security tests
# (nix/tests/invariants.nix) boot it as it is, on x86_64 too.
{ config, lib, ... }:
{
  imports = [
    ./boot.nix
    ./data.nix
    ./users.nix
    ./metadata-firewall.nix
    ./teleport-node.nix
    ./idle.nix
    ./identities.nix
    ./tools.nix
    ./sessions.nix
  ];

  system.stateVersion = "26.11";

  # The deployment's name (the Teleport node's too); the generic image's
  # default until it has one.
  networking.hostName = lib.mkIf (config.devbox.config != null) config.devbox.config.name;

  # People reach the box through Teleport alone: no sshd, and nothing
  # manages accounts but this configuration.
  services.openssh.enable = lib.mkForce false;
  users.mutableUsers = false;

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    # dev and the agents use the daemon (Flox environments); the metadata
    # firewall keeps its build users off the metadata server. Only root is
    # trusted (NixOS's default; devbox check requires exactly that).
    allowed-users = [
      "root"
      "dev"
      "@agents"
    ];
  };
}
