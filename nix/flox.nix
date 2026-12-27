# Flox, for repositories' own environments (ADR 0001: the system's tools are
# Nix packages; Flox only activates what a repository's .flox declares).
# Built by Flox against its own nixpkgs and served from its cache, which the
# box (and CI) trust; its flake's inputs stay in the store so the boot-time
# evaluation needs no network.
{
  lib,
  pkgs,
  flox,
  ...
}:
{
  environment.systemPackages = [ flox.packages.${pkgs.stdenv.hostPlatform.system}.flox ];

  system.extraDependencies = [ flox.outPath ] ++ lib.mapAttrsToList (_: i: i.outPath) flox.inputs;

  nix.settings = {
    extra-substituters = [ "https://cache.flox.dev?priority=50" ];
    extra-trusted-public-keys = [ "flox-cache-public-1:7F4OyH7ZCnFhcze3fJdfyXYLQw/aV7GEed86nQ7IsOs=" ];
  };
}
