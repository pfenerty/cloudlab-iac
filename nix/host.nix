# The devbox host: a NixOS GCE VM on Axion (C4A: aarch64, EFI, NVMe disks,
# gVNIC). This file is the machine; boot.nix reads the deployment in at boot.
{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:
{
  imports = [
    "${modulesPath}/virtualisation/google-compute-image.nix"
    ./boot.nix
    ./gce.nix
    ./data.nix
    ./users.nix
    ./metadata-firewall.nix
    ./teleport-node.nix
    ./idle.nix
    ./identities.nix
    ./tools.nix
    ./sessions.nix
    ./flox.nix
    ./image-paths.nix
  ];

  system.stateVersion = "26.11";

  # The deployment's name (the Teleport node's too); the generic image's
  # default until it has one.
  networking.hostName = lib.mkIf (config.devbox.config != null) config.devbox.config.name;

  # The image: C4A boots only EFI, and the template's boot disk is larger
  # than the image (the root partition grows to fill it at first boot).
  virtualisation.googleComputeImage.efi = true;
  virtualisation.diskSize = "auto";
  # Arm GCE's serial console, for get-serial-port-output.
  boot.kernelParams = [ "console=ttyAMA0" ];

  # People reach the box through Teleport alone: no sshd, and the guest
  # agent manages no accounts (mutableUsers is off) and runs no startup
  # scripts. The template's metadata hands over the config (boot.nix), not a
  # script.
  services.openssh.enable = lib.mkForce false;
  users.mutableUsers = false;
  systemd.services.google-startup-scripts.wantedBy = lib.mkForce [ ];
  systemd.services.google-shutdown-scripts.wantedBy = lib.mkForce [ ];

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

  environment.systemPackages = [ pkgs.curl ];
}
