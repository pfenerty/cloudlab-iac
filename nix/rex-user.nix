# Rex for dev (nix/rex.nix, an arm64 release binary): always running (so
# its tailnet device, "devbox", stays online for Rex on iPhone), with its
# state on the data disk. Rex keys its state by machine ID and every VM has
# a new one: each start drops the previous VM's claim and takes the state
# over (the same tailnet device, signed in once per disk).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.devbox.config;
  rex = pkgs.callPackage ./rex.nix { };
in
{
  nixpkgs.config.allowUnfreePredicate = p: lib.getName p == "rex";
  environment.systemPackages = [ rex ];
  systemd.user.services.rex = {
    description = "Rex server";
    wantedBy = [ "default.target" ];
    unitConfig.ConditionUser = "dev";
    serviceConfig = {
      ExecStartPre = "-${pkgs.coreutils}/bin/rm -f %h/.local/state/rex/machine-owner";
      ExecStart = "${rex}/bin/rex server run --log-format text --tailscale --tailscale-hostname ${
        if cfg == null then "devbox" else cfg.name
      }";
      Restart = "always";
      RestartSec = 5;
    };
  };
}
