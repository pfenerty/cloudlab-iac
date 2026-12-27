# Power off when idle (the Go devbox-idle, internal/box/idle.go), every 5
# minutes from 10 minutes after boot. The next `devbox up` makes a fresh VM.
# Its thresholds (idle minutes, the hard uptime cap) are in the config.
{
  config,
  lib,
  pkgs,
  ...
}:
lib.mkIf (config.devbox.config != null) {
  systemd.services.devbox-idle = {
    description = "Power off the dev workspace when idle";
    path = [
      pkgs.procps
      pkgs.coreutils
      pkgs.util-linux
      config.systemd.package
    ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${config.devbox.package}/bin/devbox box devbox-idle";
    };
  };
  systemd.timers.devbox-idle = {
    description = "Check whether the dev workspace is idle";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "10min";
      OnUnitActiveSec = "5min";
    };
  };
}
