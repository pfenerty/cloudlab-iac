# Flox, for repositories' own environments (ADR 0001: the system's tools are
# Nix packages; Flox only activates what a repository's .flox declares).
#
# Flox's own build (its flake, v1.21.1, against its own nixpkgs), taken from
# its cache by store path rather than evaluated: evaluating its flake fetches
# git dependencies, which the boot-time rebuild can't. The path is what
# `nix eval --raw github:flox/flox/v1.21.1#packages.aarch64-linux.flox`
# gives; cache.flox.dev serves it, signed with Flox's key.
{ ... }:
let
  flox = builtins.fetchClosure {
    fromStore = "https://cache.flox.dev";
    fromPath = /nix/store/11jj5cvmq0sb8ffj5x6rshs7g4nw2xd3-flox-1.21.1-g532ba35;
    inputAddressed = true;
  };
in
{
  environment.systemPackages = [ flox ];

  nix.settings = {
    experimental-features = [ "fetch-closure" ];
    extra-substituters = [ "https://cache.flox.dev?priority=50" ];
    extra-trusted-public-keys = [ "flox-cache-public-1:7F4OyH7ZCnFhcze3fJdfyXYLQw/aV7GEed86nQ7IsOs=" ];
  };
}
