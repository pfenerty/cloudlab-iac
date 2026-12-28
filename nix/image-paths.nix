# Store paths the image carries beyond the system itself, kept in the
# system's closure so they're in the image and stay rooted:
#
#   repos          each mapped repository's Flox environment: the paths its
#                  lock names (scripts/devbox-nixos-envs; nothing activated,
#                  so no repository's hook runs). A repository's
#                  `flox activate` then downloads none of its packages.
#   build_inputs   what the boot rebuild needs to build a deployment's
#                  system from this one, beyond what the system already holds
#                  (scripts/devbox-nixos-build-inputs), so boot downloads
#                  nothing.
#
# The list is DEVBOX_IMAGE_PATHS (a JSON file; evaluating with it needs
# --impure, and every path in it already in the store: CI substitutes them
# first). The system links the list in, and devbox-rebuild passes it on, so
# the system each boot builds keeps the same paths.
{
  lib,
  pkgs,
  ...
}:
let
  file = builtins.getEnv "DEVBOX_IMAGE_PATHS";
  list = if file == "" then null else lib.importJSON file;
  paths =
    if list == null then
      [ ]
    else
      lib.unique (lib.concatLists (lib.attrValues (list.repos or { })) ++ list.build_inputs or [ ]);
  # The list itself, without references: extraDependencies roots the paths.
  copy = pkgs.writeText "devbox-image-paths.json" (builtins.toJSON list);
in
{
  assertions = lib.optional (list != null) {
    assertion = list.version == 1;
    message = "DEVBOX_IMAGE_PATHS: version ${toString list.version}, expected 1";
  };

  system.extraDependencies = map builtins.storePath paths;

  system.systemBuilderCommands = lib.mkIf (list != null) ''
    ln -s ${copy} $out/devbox-image-paths.json
  '';
}
