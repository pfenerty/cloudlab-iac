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
{ lib, ... }:
let
  file = builtins.getEnv "DEVBOX_IMAGE_PATHS";
  # Its text only: on the box the list is the system's own copy, a store
  # path whose string would carry that path's references along.
  list =
    if file == "" then
      null
    else
      builtins.fromJSON (builtins.unsafeDiscardStringContext (builtins.readFile file));
  paths =
    if list == null then
      [ ]
    else
      lib.unique (lib.concatLists (lib.attrValues (list.repos or { })) ++ list.build_inputs or [ ]);
  # The list itself, without references (toFile builds nothing, so nothing
  # it names becomes one): extraDependencies roots the paths.
  copy = builtins.toFile "devbox-image-paths.json" (builtins.toJSON list);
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
