# The deployment comes in at boot (ADR 0001, lab-9v1.5 option B).
#
# The image is generic: built with no config, it has devbox.config = null.
# At boot, devbox-setup (the Go helper) fetches the template's devbox-config
# from the metadata server and writes /etc/devbox/config.json (plus the
# credential configs and access summaries). Then this box rebuilds itself
# from the flake the image carries, with DEVBOX_CONFIG pointing at that file
# (an impure evaluation: the file is outside the flake), and switches to the
# result. Every module then reads the deployment from config.devbox.config:
# users, tbots, Teleport and the rest are still declared in Nix.
#
# Everything the evaluation needs is in the image's store: the flake's own
# source and its locked nixpkgs. On the box, the same loop works by hand:
#   sudo DEVBOX_CONFIG=/etc/devbox/config.json \
#     DEVBOX_IMAGE_PATHS=$(readlink -f /run/current-system/devbox-image-paths.json) \
#     nixos-rebuild switch --impure --flake /etc/devbox/flake#devbox
{
  config,
  lib,
  pkgs,
  self,
  nixpkgs,
  nixpkgs-unstable,
  ...
}:
let
  path = builtins.getEnv "DEVBOX_CONFIG";
  devbox = self.packages.${pkgs.stdenv.hostPlatform.system}.devbox;
  rebuild = pkgs.writeShellApplication {
    name = "devbox-rebuild";
    runtimeInputs = [
      config.nix.package
      pkgs.coreutils
      pkgs.gnugrep
      config.systemd.package
    ];
    text = ''
      # devbox-rebuild: build this box's system from the flake with
      # /etc/devbox/config.json read in, and switch to it if it differs.
      export DEVBOX_CONFIG=/etc/devbox/config.json
      # The extra paths the image was built with (nix/image-paths.nix): the
      # running system carries the list.
      if [ -e /run/current-system/devbox-image-paths.json ]; then
        DEVBOX_IMAGE_PATHS=$(readlink -f /run/current-system/devbox-image-paths.json)
        export DEVBOX_IMAGE_PATHS
      fi
      out=$(nix build --impure --no-link --print-out-paths \
        "path:${self}#nixosConfigurations.devbox.config.system.build.toplevel")
      status=0
      if [ "$out" = "$(readlink -f /run/current-system)" ]; then
        echo "devbox-rebuild: already running $out"
      else
        nix-env --profile /nix/var/nix/profiles/system --set "$out"
        # Non-zero when any unit failed to (re)start: reported, but the rest
        # still has to come up.
        "$out/bin/switch-to-configuration" switch || status=$?
      fi
      # At boot, multi-user.target is still on its way up (this runs as part
      # of it), so the switch doesn't start the units the new system adds to
      # it (Teleport, the tbots). Start whatever it wants, every time (a
      # retry after a failed switch too); running ones are left alone.
      # --no-block: this unit is one of them.
      # One at a time: a single name that isn't a unit (Wants can list
      # those) would refuse the whole start.
      mapfile -t wants < <(systemctl show --property=Wants --value multi-user.target | tr ' ' '\n' | grep .)
      for u in "''${wants[@]}"; do
        [ "$(systemctl show --property=LoadState --value "$u")" = loaded ] || continue
        # Targets such as network.target come up on their own and refuse a
        # start by hand.
        [ "$(systemctl show --property=RefuseManualStart --value "$u")" = no ] || continue
        systemctl start --no-block "$u" || echo "devbox-rebuild: couldn't start $u"
      done
      if [ "$status" != 0 ]; then
        # On the serial console, for a box nobody can reach yet.
        echo "devbox-rebuild: failed ($status)"
        systemctl --failed --no-pager --plain --no-legend || true
        ls -l /dev/disk/by-id/ 2>&1 || true
        for m in /sys/class/nvme/*/model; do echo "$m: $(cat "$m")"; done 2>&1 || true
      fi
      # The hostname the new system names (the deployment's), now: the
      # switch writes /etc/hostname but leaves the running one.
      hostnamectl --transient hostname "$(cat /etc/hostname)" || true
      exit "$status"
    '';
  };
in
{
  options.devbox = {
    config = lib.mkOption {
      type = lib.types.nullOr (lib.types.attrsOf lib.types.anything);
      default = if path == "" then null else builtins.fromJSON (builtins.readFile path);
      defaultText = lib.literalExpression "the JSON at $DEVBOX_CONFIG, or null";
      description = "The deployment's devbox-config document (internal/config), or null in the generic image.";
    };
    package = lib.mkOption {
      type = lib.types.package;
      default = devbox;
      defaultText = lib.literalExpression "self.packages.\${system}.devbox";
      description = "The devbox tool, whose multi-call binary is every on-box helper.";
    };
  };

  config = {
    assertions = [
      {
        assertion = config.devbox.config == null || config.devbox.config.version or null == 1;
        message = "devbox: /etc/devbox/config.json is not a version 1 devbox-config";
      }
    ];

    # The flake, at a fixed path for people, and its inputs kept in the
    # store so the boot-time evaluation needs no network.
    environment.etc."devbox/flake".source = self;
    system.extraDependencies = [
      self.outPath
      nixpkgs.outPath
      nixpkgs-unstable.outPath
    ];
    # nixpkgs for nix-shell and `nix run nixpkgs#...`: the same pinned one.
    nix.registry.nixpkgs.flake = nixpkgs;
    nix.nixPath = [ "nixpkgs=${nixpkgs}" ];

    environment.systemPackages = [
      config.devbox.package
      rebuild
    ];

    systemd.services.devbox-setup = {
      description = "Read the devbox config from the template's metadata, and rebuild the box with it";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      # The units it brings in (Teleport, tbots) come after it on first boot
      # because they don't exist until it switches.
      restartIfChanged = false;
      unitConfig.StartLimitIntervalSec = 0;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = 10;
        StandardOutput = "journal+console";
        StandardError = "journal+console";
      };
      path = [ config.nix.package ];
      script = ''
        ${lib.getExe' config.devbox.package "devbox"} box devbox-setup
        ${lib.getExe rebuild}
      '';
    };
  };
}
