# The devbox host: a NixOS GCE VM on Axion (C4A: aarch64, EFI, NVMe disks,
# gVNIC). system.nix is the box; this file makes it that image, and
# boot.nix reads the deployment in at boot.
{
  lib,
  pkgs,
  modulesPath,
  ...
}:
{
  imports = [
    "${modulesPath}/virtualisation/google-compute-image.nix"
    ./system.nix
    ./gce.nix
    ./flox.nix
    ./rex-user.nix
    ./image-paths.nix
  ];

  # The image: C4A boots only EFI, and the template's boot disk is larger
  # than the image (the root partition grows to fill it at first boot).
  virtualisation.googleComputeImage.efi = true;
  virtualisation.diskSize = "auto";
  # Arm GCE's serial console, for get-serial-port-output.
  boot.kernelParams = [ "console=ttyAMA0" ];

  # The guest agent runs no startup scripts: the template's metadata hands
  # over the config (boot.nix), not a script.
  systemd.services.google-startup-scripts.wantedBy = lib.mkForce [ ];
  systemd.services.google-shutdown-scripts.wantedBy = lib.mkForce [ ];
}
