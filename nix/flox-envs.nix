# Mapped repositories' Flox environments, preloaded: the store paths their
# locks name (scripts/devbox-nixos-envs lists them; nothing is activated, so
# no repository's hook runs), kept in the system's closure, so they're in the
# image and stay rooted. A repository's `flox activate` then has its packages
# without downloading them.
#
# The list is DEVBOX_IMAGE_ENVS (a JSON file; evaluating with it needs
# --impure, and every path in it already in the store: CI substitutes them
# first). The system links the list in, and devbox-rebuild passes it on, so
# the system each boot builds keeps the same paths.
{
  lib,
  pkgs,
  ...
}:
let
  file = builtins.getEnv "DEVBOX_IMAGE_ENVS";
  envs = if file == "" then null else lib.importJSON file;
  paths = if envs == null then [ ] else lib.unique (lib.concatLists (lib.attrValues envs.repos));
  # The list itself, without references: extraDependencies roots the paths.
  list = pkgs.writeText "devbox-image-envs.json" (builtins.toJSON envs);
in
{
  assertions = lib.optional (envs != null) {
    assertion = envs.version == 1;
    message = "DEVBOX_IMAGE_ENVS: version ${toString envs.version}, expected 1";
  };

  system.extraDependencies = map builtins.storePath paths;

  system.systemBuilderCommands = lib.mkIf (envs != null) ''
    ln -s ${list} $out/devbox-image-envs.json
  '';
}
