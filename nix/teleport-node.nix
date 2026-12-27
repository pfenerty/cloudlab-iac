# The box as a Teleport node: SSH through the cluster only, joined with the
# VM's Google identity (GCP join). Its identity is on the data disk
# (/data/teleport), so the node keeps its name across VMs. Only with a
# deployment's config: the generic image joins nothing.
{
  config,
  lib,
  pkgs,
  self,
  ...
}:
let
  cfg = config.devbox.config;
  teleport = config.devbox.teleportPackage;
in
{
  options.devbox.teleportPackage = lib.mkOption {
    type = lib.types.package;
    default = self.packages.${pkgs.stdenv.hostPlatform.system}.teleport;
    defaultText = lib.literalExpression "self.packages.\${system}.teleport";
    description = "Teleport's release binaries, at the cluster's version (nix/teleport.nix).";
  };

  config = lib.mkMerge [
    { environment.systemPackages = [ teleport ]; }

    (lib.mkIf (cfg != null) {
      assertions = [
        {
          assertion = cfg.teleport.version == teleport.version;
          message = "devbox: the cluster runs Teleport ${cfg.teleport.version}, the image has ${teleport.version} (nix/teleport.nix)";
        }
      ];

      environment.etc."teleport.yaml".text = builtins.toJSON {
        version = "v3";
        teleport = {
          nodename = cfg.name;
          data_dir = "/data/teleport";
          proxy_server = cfg.teleport.proxy_addr;
          join_params = {
            method = "gcp";
            token_name = cfg.teleport.node_token_name;
          };
          log = {
            output = "stderr";
            severity = "INFO";
          };
        };
        auth_service.enabled = false;
        proxy_service.enabled = false;
        ssh_service = {
          enabled = true;
          labels = {
            env = "dev";
            kind = "persistent";
          };
        };
      };

      systemd.services.teleport = {
        description = "Teleport node";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        # After the data disk when there is one, but not only with one: a box
        # whose disk didn't mount must still be reachable (it joins afresh,
        # its identity on the boot disk).
        after = [
          "network-online.target"
          "data.mount"
          "devbox-data-dirs.service"
        ];
        unitConfig.StartLimitIntervalSec = 0;
        preStart = "mkdir -p -m 0700 /data/teleport";
        restartTriggers = [ config.environment.etc."teleport.yaml".source ];
        serviceConfig = {
          ExecStart = "${teleport}/bin/teleport start --config /etc/teleport.yaml";
          ExecReload = "${pkgs.coreutils}/bin/kill -HUP $MAINPID";
          Restart = "always";
          RestartSec = 15;
          LimitNOFILE = 524288;
        };
      };
    })
  ];
}
