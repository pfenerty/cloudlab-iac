# The data disk (the template's "data" disk, /dev/disk/by-id/google-data):
# everything worth keeping across VMs. Formatted only if blank, mounted at
# /data, with /home bound onto /data/home. nofail: a VM without one (an image
# test) still boots.
{ lib, ... }:
let
  dataDisk = "/dev/disk/by-id/google-data";
in
{
  fileSystems."/data" = {
    device = dataDisk;
    fsType = "ext4";
    autoFormat = true;
    options = [
      "discard"
      "nofail"
      "x-systemd.device-timeout=60s"
    ];
  };

  fileSystems."/home" = {
    device = "/data/home";
    fsType = "none";
    options = [
      "bind"
      "nofail"
    ];
    depends = [ "/data" ];
  };

  # The directories the binds and services need, on the disk, before /home
  # is bound (tmpfiles runs too late for that).
  systemd.services.devbox-data-dirs = {
    description = "Make the data disk's top-level directories";
    unitConfig = {
      DefaultDependencies = false;
      RequiresMountsFor = "/data";
      ConditionPathIsMountPoint = "/data";
    };
    before = [ "home.mount" ];
    wantedBy = [ "home.mount" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      mkdir -p /data/home /data/docker /data/teleport
      chmod 0700 /data/teleport
    '';
  };

  # Each home is its owner's alone; enforced on every boot, since the disk
  # outlives any one VM (users.nix sets the same for homes it creates).
  systemd.tmpfiles.rules = lib.mkAfter [ "z /home/dev 0750 - - -" ];
}
