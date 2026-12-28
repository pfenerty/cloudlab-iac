# What has to be in each home (on the data disk) before its owner's first
# session. Done as the user, by a oneshot per user: root never writes
# through a path in a home a user controls.
#
#   everyone      an empty ~/.zshenv, so zsh's new-user wizard never stops a
#                 login; the Claude sandbox's writable caches, which have to
#                 exist before Claude starts (bubblewrap can't bind a missing
#                 path)
#   dev           git signing with your Mac's key through the forwarded
#                 agent (~/.gitconfig.local, included from ~/.gitconfig);
#                 and what the Ubuntu image (before ADR 0001) left on the
#                 data disk that would shadow this image's packages: ~/.local/bin/{claude,rex,rex-open}
#                 and Rex's user unit in ~/.config
#   agents        ~/.local/bin/claude goes the same way; Claude Code's
#                 apiKeyHelper set (api_key auth) or removed (subscription)
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.devbox.config;
  agents = if cfg == null then { } else cfg.agents;
  sandboxDirs =
    if cfg == null then
      [ ]
    else
      map (d: lib.escapeShellArg (lib.removePrefix "~/" d)) cfg.claude.sandbox_write;
  apiKeySecret = if cfg == null then null else cfg.claude.anthropic_api_key_secret;
  helperFilter =
    if cfg != null && cfg.claude.auth == "api_key" then
      ".apiKeyHelper = ${builtins.toJSON "devbox-agent-secret ${apiKeySecret}"}"
    else
      "del(.apiKeyHelper)";
  git = if cfg == null then null else cfg.dev.git or null;

  common = ''
    cd "$HOME"
    [ -e .zshenv ] || [ -L .zshenv ] || : >.zshenv
    ${lib.optionalString (sandboxDirs != [ ]) "mkdir -p ${lib.concatStringsSep " " sandboxDirs}"}
    rm -f .local/bin/claude
  '';

  devScript = pkgs.writeShellApplication {
    name = "devbox-dev-session";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
    ];
    text =
      common
      + ''
        rm -f .local/bin/rex .local/bin/rex-open
        rm -rf .config/systemd/user/rex.service .config/systemd/user/rex.service.d
        rm -f .config/systemd/user/default.target.wants/rex.service
      ''
      + lib.optionalString (git != null) ''
        # Commits and tags signed with the key in the forwarded agent;
        # without it a commit fails rather than going unsigned.
        mkdir -p .config/git
        echo ${lib.escapeShellArg "${git.email} ${git.signing_key}"} >.config/git/allowed_signers
        f=.gitconfig.local
        rm -f "$f"
        git config --file "$f" user.name ${lib.escapeShellArg git.name}
        git config --file "$f" user.email ${lib.escapeShellArg git.email}
        git config --file "$f" user.signingkey ${lib.escapeShellArg "key::${git.signing_key}"}
        git config --file "$f" gpg.format ssh
        git config --file "$f" gpg.ssh.allowedSignersFile "$HOME/.config/git/allowed_signers"
        git config --file "$f" commit.gpgsign true
        git config --file "$f" tag.gpgsign true
        [ -e .gitconfig ] || git config --file .gitconfig include.path "$HOME/.gitconfig.local"
      '';
  };

  agentScript =
    name:
    pkgs.writeShellApplication {
      name = "devbox-agent-${name}-session";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.jq
      ];
      text = common + ''
        mkdir -p .claude
        f=.claude/settings.json
        [ -s "$f" ] || echo '{}' >"$f"
        jq ${lib.escapeShellArg helperFilter} "$f" >"$f.new"
        mv "$f.new" "$f"
      '';
    };

  unit = user: uid: script: {
    description = "${user}'s home, before its first session";
    wantedBy = [ "multi-user.target" ];
    after = [
      "home.mount"
      "devbox-homes.service"
      "devbox-setup.service"
    ];
    before = [ "user@${toString uid}.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = user;
      ExecStart = lib.getExe script;
    };
  };
in
lib.mkIf (cfg != null) {
  systemd.services = {
    devbox-dev-session = unit "dev" 2000 devScript;
  }
  // lib.mapAttrs' (
    name: a: lib.nameValuePair "devbox-agent-${name}-session" (unit a.user a.uid (agentScript name))
  ) agents;
}
