# What every session gets: the tools devbox-base had, as system packages
# (from the pinned unstable input, as Flox's catalog gave them), Docker,
# login profiles, Claude Code's managed settings, GitHub's SSH host keys, and
# Rex for dev. Flox stays only for repositories' own environments (ADR 0001).
{
  config,
  lib,
  pkgs,
  nixpkgs-unstable,
  ...
}:
let
  cfg = config.devbox.config;
  unstable = import nixpkgs-unstable {
    inherit (pkgs.stdenv.hostPlatform) system;
    config.allowUnfreePredicate = p: lib.getName p == "claude-code";
  };
  rex = pkgs.callPackage ./rex.nix { };

  claudeAuth = if cfg == null then null else cfg.claude.auth;
  oauthSecret = if cfg == null then null else cfg.claude.claude_oauth_token_secret;
  devIdentity = if cfg == null then null else cfg.dev.identity or null;

  # Login shells' environment (bash's /etc/profile, zsh's /etc/zprofile).
  # POSIX sh: zsh reads it under `emulate sh`. A login can read it more than
  # once, so each PATH entry is added only if it's missing.
  profile = pkgs.writeText "devbox-profile.sh" (
    ''
      devbox_uid=$(id -u)
      # ~/.local/bin, and XDG_RUNTIME_DIR (a shell from sudo -i, as
      # devbox-agent starts, has none; systemctl --user needs it).
      case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) PATH="$HOME/.local/bin:$PATH" ;; esac
      if [ -z "''${XDG_RUNTIME_DIR:-}" ] && [ -d "/run/user/$devbox_uid" ]; then
        export XDG_RUNTIME_DIR="/run/user/$devbox_uid"
      fi
      devbox_agent=
      case " $(id -nG) " in *" agents "*) devbox_agent=1 ;; esac
      # dev and agents: their own rootless Docker.
      if [ "$devbox_uid" = 2000 ] || [ -n "$devbox_agent" ]; then
        export DOCKER_HOST="unix:///run/user/$devbox_uid/docker.sock"
      fi
      # dev's claude is the wrapper that hands off to an agent identity.
      if [ "$devbox_uid" = 2000 ]; then
        case ":$PATH:" in *:/usr/local/lib/devbox/dev-bin:*) ;; *) PATH="/usr/local/lib/devbox/dev-bin:$PATH" ;; esac
    ''
    + lib.optionalString (devIdentity != null) ''
      # dev's own Google identity (devbox-dev@, read-only); its plans skip
      # the state lock, which it can't write. Apply from your Mac.
      export GOOGLE_APPLICATION_CREDENTIALS=/etc/devbox/dev-gcp-credentials.json
      export CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE=/etc/devbox/dev-gcp-credentials.json
      export CLOUDSDK_CORE_PROJECT=${lib.escapeShellArg cfg.project}
      export TF_CLI_ARGS_plan=-lock=false
    ''
    + ''
      fi
      if [ -n "$devbox_agent" ]; then
        # The gh wrapper (GH_TOKEN is the one credential gh takes only from
        # the environment) first; devbox-agent-env does the same after a
        # Flox activation.
        case ":$PATH:" in *:/usr/local/lib/devbox-agent/bin:*) ;; *) PATH="/usr/local/lib/devbox-agent/bin:$PATH" ;; esac
    ''
    + lib.optionalString (claudeAuth == "subscription" && oauthSecret != null) ''
      # Claude Code: your plan's token (claude setup-token) from Secret
      # Manager, as this agent's identity, cached for an hour.
      if [ -z "''${CLAUDE_CODE_OAUTH_TOKEN:-}" ] && [ -d "/run/user/$devbox_uid" ]; then
        devbox_t=/run/user/$devbox_uid/claude-oauth-token
        if [ ! -s "$devbox_t" ] || [ -n "$(find "$devbox_t" -mmin +60 2>/dev/null)" ]; then
          (umask 077; devbox-agent-secret ${lib.escapeShellArg oauthSecret} >"$devbox_t.new" 2>/dev/null &&
            mv "$devbox_t.new" "$devbox_t") || rm -f "$devbox_t.new"
        fi
        [ -s "$devbox_t" ] && export CLAUDE_CODE_OAUTH_TOKEN="$(cat "$devbox_t")"
        unset devbox_t
      fi
    ''
    + ''
      fi
      export PATH
      unset devbox_uid devbox_agent
    ''
  );
in
{
  environment.systemPackages =
    (with unstable; [
      atuin
      bat
      beads
      carapace
      chezmoi
      claude-code
      delta
      duf
      dust
      eza
      fd
      fluxcd
      fzf
      gh
      git
      google-cloud-sdk
      jq
      k9s
      kubectl
      lazygit
      repomix
      ripgrep
      starship
      stern
      tektoncd-cli
      zoxide
    ])
    ++ [
      # Claude Code's Bash sandbox.
      pkgs.bubblewrap
      pkgs.socat
      pkgs.python3
      rex
    ];

  # Docker. Rootful, for devbox-admin alone (Talos-in-Docker needs
  # privileged containers; the docker group has no members). dev and each
  # agent user get a rootless daemon of their own instead, in their own user
  # namespace: its containers are their processes, so the metadata firewall
  # covers them, and they can't reach the box's loopback.
  virtualisation.docker = {
    enable = true;
    daemon.settings.data-root = "/data/docker";
    rootless.enable = true;
  };
  systemd.services.docker.unitConfig.RequiresMountsFor = "/data/docker";
  systemd.user.services.docker.unitConfig = {
    ConditionUser = lib.mkForce "|dev";
    ConditionGroup = "|agents";
  };
  boot.kernelModules = [ "br_netfilter" ];
  # Docker's own (iptables-nft) rules must survive nftables reloads.
  networking.nftables.flushRuleset = false;

  # Login shells (bash and zsh). For dev's first interactive zsh login on a
  # data disk without them, its dotfiles (devbox-dotfiles, chezmoi).
  environment.loginShellInit = ''
    if [ -n "''${ZSH_VERSION:-}" ]; then emulate sh -c '. ${profile}'; else . ${profile}; fi
  '';
  programs.zsh.loginShellInit = ''
    if [[ -o interactive && -t 0 && $USER == dev && ! -d ~/.local/share/chezmoi/.git ]]; then
      devbox-dotfiles
    fi
  '';

  # Claude Code's managed settings, for every user (the module's
  # claude_managed_settings): the SessionStart hook and the Bash sandbox.
  environment.etc."claude-code/managed-settings.json" = lib.mkIf (cfg != null) {
    text = builtins.toJSON cfg.claude.managed_settings;
  };

  # GitHub's SSH host keys (api.github.com/meta), pinned rather than trusted
  # on first use.
  programs.ssh.knownHosts."github.com".publicKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
  programs.ssh.knownHosts."github.com-ecdsa" = {
    hostNames = [ "github.com" ];
    publicKey = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBEmKSENjQEezOmxkZMy7opKgwFB9nkt5YRrYMjNuG5N87uRgg6CLrbo5wAdT/y6v0mKV0U2w0WZ2YB/++Tpockg=";
  };
  programs.ssh.knownHosts."github.com-rsa" = {
    hostNames = [ "github.com" ];
    publicKey = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQCj7ndNxQowgcQnjshcLrqPEiiphnt+VTTvDP6mHBL9j1aNUkY4Ue1gvwnGLVlOhGeYrnZaMgRK6+PKCUXaDbC7qtbW8gIkhL7aGCsOr/C56SJMy/BCZfxd1nWzAOxSDPgVsmerOBYfNqltV9/hWCqBywINIR+5dIg6JTJ72pcEpEjcYgXkE2YEFXV1JHnsKgbLWNlhScqb2UmyRkQyytRLtL+38TGxkxCflmO+5Z8CSSNY7GidjMIZ7Q4zMjA2n1nGrlTDkzwDCsw+wqFPGQA179cnfGWOWRVruj16z6XyvxvjJwbz0wQZ75XK5tKSb7FNyeIEs4TT4jk+S4dhPeAUC5y+bDYirYgM4GC7uEnztnZyaVWQ7B381AK4Qdrwt51ZqExKbQpTUNn+EjqoTwvqNj4kqx5QUCI0ThS/YkOxJCXmPUWZbhjpCg56i+2aB6CmK2JGhn57K5mj0MNdBXA4/WnwH6XoPWJzK5Nyu2zB3nAZp+S5hpQs+p1vN1/wsjk=";
  };

  # Rex for dev: always running (so its tailnet device, "devbox", stays
  # online for Rex on iPhone), with its state on the data disk. Rex keys its
  # state by machine ID and every VM has a new one: each start drops the
  # previous VM's claim and takes the state over (the same tailnet device,
  # signed in once per disk).
  nixpkgs.config.allowUnfreePredicate = p: lib.getName p == "rex";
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
