# People and agents on the box (lab-w1z's rules), from the deployment's
# config. Fixed UIDs (and same-numbered groups, as Ubuntu's useradd made
# them), so files on the data disk keep their owners across VMs.
#
#   dev           you, UID 2000. Not root: sudo only to become an agent user,
#                 and devbox-check as root. No docker group, no metadata
#                 server (metadata-firewall.nix).
#   devbox-admin  root on the box, for people, through Teleport's
#                 devbox-admin role (per-session MFA). Home on the boot disk.
#   agent-NAME    one per agent identity, in the agents group. No sudo.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.devbox.config;
  agents = if cfg == null then { } else cfg.agents;
  devbox = config.devbox.package;

  # The config names shells by their Ubuntu paths (/usr/bin/zsh); here
  # they're packages.
  shells = {
    zsh = pkgs.zsh;
    bash = pkgs.bashInteractive;
  };
  shellOf =
    path:
    let
      name = baseNameOf (if path == null then "bash" else path);
    in
    shells.${name} or (throw "devbox: no package for the shell ${path}");
  devShell = shellOf (if cfg == null then "zsh" else cfg.dev.shell);
  agentShell = shellOf (if cfg == null then "bash" else cfg.agent_shell);

  devboxCheck = "${devbox}/bin/devbox box devbox-check";
in
{
  users.groups = {
    dev.gid = 2000;
    devbox-admin.gid = 2050;
    agents.gid = 2100;
  }
  // lib.mapAttrs' (_: a: lib.nameValuePair a.user { gid = a.uid; }) agents;

  users.users = {
    dev = {
      uid = 2000;
      group = "dev";
      isNormalUser = true;
      home = "/home/dev";
      homeMode = "750";
      shell = devShell;
      # Its user services (Rex) start at boot without a login.
      linger = true;
    };
    devbox-admin = {
      uid = 2050;
      group = "devbox-admin";
      isNormalUser = true;
      home = "/var/lib/devbox-admin";
      shell = pkgs.bashInteractive;
    };
  }
  // lib.mapAttrs' (
    _: a:
    lib.nameValuePair a.user {
      uid = a.uid;
      group = a.user;
      extraGroups = [ "agents" ];
      isNormalUser = true;
      home = a.home;
      homeMode = "750";
      shell = agentShell;
      # /run/user/UID (and its rootless Docker) without a login.
      linger = true;
    }
  ) agents;

  # The homes, on the data disk. NixOS makes them at activation, before
  # /home is bound onto the disk, so a blank disk would hide them: tmpfiles
  # runs after the mounts, makes any that's missing and, since the disk
  # outlives any one VM, holds each to its owner alone on every boot.
  systemd.tmpfiles.rules = [
    "d /home/dev 0750 dev dev -"
  ]
  ++ lib.mapAttrsToList (_: a: "d ${a.home} 0750 ${a.user} ${a.user} -") agents;

  programs.zsh.enable = devShell == pkgs.zsh || agentShell == pkgs.zsh;

  # sudo: dev may run anything as an agent user (devbox-agent starts their
  # sessions), and devbox-check exactly as `devbox check` runs it (the
  # binary re-runs itself: internal/box/check.go). Nothing else as root.
  security.sudo = {
    enable = true;
    execWheelOnly = false;
    extraRules = [
      {
        users = [ "dev" ];
        runAs = "%agents";
        commands = [
          {
            command = "ALL";
            options = [ "NOPASSWD" ];
          }
        ];
      }
      {
        users = [ "dev" ];
        runAs = "root";
        commands = [
          {
            command = devboxCheck;
            options = [ "NOPASSWD" ];
          }
          {
            command = "${devboxCheck} --wait";
            options = [ "NOPASSWD" ];
          }
        ];
      }
      {
        users = [ "devbox-admin" ];
        commands = [
          {
            command = "ALL";
            options = [ "NOPASSWD" ];
          }
        ];
      }
    ];
  };
}
