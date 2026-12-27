# Each identity's credentials (agent identities, and dev's if it has one),
# all short-lived and kept fresh by Teleport Machine ID.
#
# One tbot per identity, as root (it joins Teleport with the VM's Google
# identity, which no user can reach), each as that identity's own bot. It
# writes into the identity's runtime directory, readable by its user alone
# (ACLs): a Google JWT (workload identity federation, through the credential
# configuration devbox-setup writes to /etc/devbox), a JWT for Octo STS
# (GitHub tokens), and a kubeconfig. When a tbot stops, so does that
# identity's access: its runtime directory goes with it.
#
# The agents' tools find their credentials in their own config files
# (lab-9v1.2), never in the environment: git asks the system credential
# helper, gcloud and the Google SDKs read ~/.config/gcloud, kubectl
# ~/.kube/config. devbox-agent-NAME-config writes the per-user ones, as that
# user (never root writing into a home a user controls).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.devbox.config;
  devbox = config.devbox.package;
  tbot = "${config.devbox.teleportPackage}/bin/tbot";
  agents = if cfg == null then { } else cfg.agents;
  github = if cfg == null then null else cfg.github or null;

  agentBinDir = "/usr/local/lib/devbox-agent/bin";
  helper = "${agentBinDir}/git-credential-devbox-github";

  # tbot's config for one identity (as modules/gcp/workspace/tbot.yaml.tftpl).
  tbotConfig =
    {
      user,
      stateDir,
      tokenName,
      botName,
      jwtDir,
      githubDir ? null,
      kubeClusters ? [ ],
      kubeDir ? null,
    }:
    builtins.toJSON {
      version = "v2";
      proxy_server = cfg.teleport.proxy_addr;
      onboarding = {
        join_method = "gcp";
        token = tokenName;
      };
      # On the boot disk: each new VM joins afresh.
      storage = {
        type = "directory";
        path = stateDir;
      };
      services = [
        {
          type = "workload-identity-jwt";
          selector.name = botName;
          audiences = [ cfg.jwt_audience ];
          destination = {
            type = "directory";
            path = jwtDir;
            readers = [ { inherit user; } ];
          };
        }
      ]
      # The same identity for Octo STS: its own audience, so a token for
      # one can't be replayed at the other.
      ++ lib.optional (githubDir != null) {
        type = "workload-identity-jwt";
        selector.name = botName;
        audiences = [ github.sts_audience ];
        destination = {
          type = "directory";
          path = githubDir;
          readers = [ { inherit user; } ];
        };
      }
      # A kubeconfig with certificates tbot renews (no exec plugin).
      ++ lib.optional (kubeClusters != [ ]) {
        type = "kubernetes/v2";
        disable_exec_plugin = true;
        selectors = map (name: { inherit name; }) kubeClusters;
        destination = {
          type = "directory";
          path = kubeDir;
          readers = [ { inherit user; } ];
        };
      };
    };

  tbotService = name: user: runDir: configFile: {
    description = "Teleport Machine ID: short-lived credentials for ${user}";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    unitConfig.StartLimitIntervalSec = 0;
    restartTriggers = [ configFile ];
    serviceConfig = {
      ExecStart = "${tbot} start -c ${configFile}";
      RuntimeDirectory = baseNameOf runDir;
      StateDirectory = "${name}-tbot";
      StateDirectoryMode = "0700";
      Restart = "always";
      RestartSec = 15;
    };
  };

  agentTbot =
    name: a:
    let
      runDir = a.run_dir;
      configFile = pkgs.writeText "tbot-${name}.yaml" (tbotConfig {
        inherit (a) user;
        stateDir = "/var/lib/devbox-agent-${name}-tbot";
        tokenName = a.token_name;
        botName = a.bot_name;
        jwtDir = dirOf a.jwt_path;
        githubDir = if github == null then null else "${runDir}/github";
        kubeClusters = lib.attrNames (a.kubernetes or { });
        kubeDir = if (a.kubeconfig or "") == "" then null else dirOf a.kubeconfig;
      });
    in
    tbotService "devbox-agent-${name}" a.user runDir configFile;

  devIdentity = if cfg == null then null else cfg.dev.identity or null;
  devTbot = tbotService "devbox-dev" "dev" "/run/devbox-dev" (
    pkgs.writeText "tbot-dev.yaml" (tbotConfig {
      user = "dev";
      stateDir = "/var/lib/devbox-dev-tbot";
      tokenName = devIdentity.token_name;
      botName = devIdentity.bot_name;
      jwtDir = dirOf devIdentity.jwt_path;
    })
  );

  # An agent's own config files: gcloud's default configuration (the
  # credential configuration and project), Application Default Credentials,
  # ~/.kube/config, and git (ssh remotes through HTTPS and the helper, and
  # commits as the GitHub App's bot). Other gcloud properties are kept.
  agentConfigScript =
    name: a:
    pkgs.writeShellApplication {
      name = "devbox-agent-${name}-config";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.git
        pkgs.curl
        pkgs.jq
        pkgs.python3
      ];
      text = ''
        creds=/etc/devbox/agent-${name}-gcp-credentials.json
        python3 - "$HOME" "$creds" ${lib.escapeShellArg cfg.project} <<'PY'
        import configparser, os, sys
        home, creds, project = sys.argv[1:]
        base = os.path.join(home, ".config", "gcloud")
        os.makedirs(os.path.join(base, "configurations"), mode=0o700, exist_ok=True)
        path = os.path.join(base, "configurations", "config_default")
        c = configparser.ConfigParser(interpolation=None)
        c.read(path)
        for section, key, value in (("auth", "credential_file_override", creds), ("core", "project", project)):
            if not c.has_section(section):
                c.add_section(section)
            c.set(section, key, value)
        with open(path + ".new", "w") as f:
            c.write(f)
        os.replace(path + ".new", path)
        with open(os.path.join(base, "active_config"), "w") as f:
            f.write("default")
        adc = os.path.join(base, "application_default_credentials.json")
        if os.path.lexists(adc):
            os.remove(adc)
        os.symlink(creds, adc)
        PY
      ''
      + lib.optionalString ((a.kubeconfig or "") != "") ''
        install -d -m 0700 "$HOME/.kube"
        ln -sfn ${lib.escapeShellArg a.kubeconfig} "$HOME/.kube/config"
      ''
      + lib.optionalString (github != null) ''
        git config --global --unset-all url.https://github.com/.insteadOf || true
        git config --global --add url.https://github.com/.insteadOf git@github.com:
        git config --global --add url.https://github.com/.insteadOf ssh://git@github.com/
        bot=${lib.escapeShellArg "${github.app_slug}[bot]"}
        if id=$(curl -fsS --retry 5 "https://api.github.com/users/${github.app_slug}%5Bbot%5D" | jq -er .id); then
          git config --global user.name "$bot"
          git config --global user.email "$id+$bot@users.noreply.github.com"
        else
          echo "devbox: couldn't look up $bot's user ID; ${a.user}'s git has no author" >&2
        fi
      '';
    };

  agentConfigService = name: a: {
    description = "${a.user}'s gcloud, kube and git config";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [
      "network-online.target"
      "home.mount"
      "devbox-setup.service"
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = a.user;
      ExecStart = lib.getExe (agentConfigScript name a);
    };
  };

  # The multi-call binary under the names the helpers are found by
  # (internal/box: AgentBinDir, the dev wrapper's directory).
  links = dir: names: map (n: "L+ ${dir}/${n} - - - - ${devbox}/bin/devbox") names;
in
{
  config = lib.mkMerge [
    {
      # Every on-box helper on PATH, under its own name (argv[0] dispatch).
      environment.systemPackages = [
        (pkgs.runCommand "devbox-helpers" { } ''
          mkdir -p $out/bin
          for n in devbox-setup devbox-agent devbox-agent-workspace devbox-agent-env \
            devbox-agent-secret devbox-idle devbox-check devbox-repo devbox-dotfiles; do
            ln -s ${devbox}/bin/devbox $out/bin/$n
          done
        '')
      ];
      systemd.tmpfiles.rules = [
        "d /usr/local/lib/devbox-agent 0755 root root -"
        "d ${agentBinDir} 0755 root root -"
        "d /usr/local/lib/devbox 0755 root root -"
        "d /usr/local/lib/devbox/dev-bin 0755 root root -"
        "L+ /usr/local/lib/devbox/claude-session-context - - - - ${devbox}/bin/devbox"
      ]
      ++ links agentBinDir [
        "gh"
        "git-credential-devbox-github"
        "devbox-github-token"
      ]
      ++ links "/usr/local/lib/devbox/dev-bin" [ "claude" ];
    }

    (lib.mkIf (cfg != null) {
      systemd.services =
        lib.mapAttrs' (name: a: lib.nameValuePair "devbox-agent-${name}-tbot" (agentTbot name a)) agents
        // lib.mapAttrs' (
          name: a: lib.nameValuePair "devbox-agent-${name}-config" (agentConfigService name a)
        ) agents
        // lib.optionalAttrs (devIdentity != null) { devbox-dev-tbot = devTbot; };
    })

    # git's credential helper for github.com, system-wide and by absolute
    # path, so neither PATH nor a user's ~/.gitconfig decides it. It answers
    # only for agent users, as their own identity; for dev it says nothing.
    # useHttpPath gives it the repo, to choose the Octo STS policy.
    (lib.mkIf (github != null) {
      programs.git = {
        enable = true;
        config.credential."https://github.com" = {
          helper = helper;
          useHttpPath = true;
        };
      };
    })
  ];
}
