# The devbox host (docs/adr/0001): a NixOS aarch64 GCE image, and the devbox
# tool built from this repository's Go code.
#
#   nix build .#devbox-image      the GCE image (a raw disk, .raw.tar.gz)
#   nix build .#devbox            the devbox tool for this machine
#   nix build .#checks.x86_64-linux.invariants   the security tests (a VM)
#
# The image is generic: it knows nothing of a deployment. At boot,
# devbox-setup writes the template's devbox-config to /etc/devbox/config.json,
# and the box rebuilds itself from this flake with that file read in
# (nix/boot.nix). Building an aarch64-linux image on a Mac needs a Linux
# builder (AGENTS.md).
{
  description = "cloudlab-iac: the devbox host and tool";

  # The OS from the stable release; the tools people and agents use (Claude
  # Code, gh, gcloud, kubectl, ...: the old devbox-base's) from unstable, as
  # Flox's catalog gave them. Both pinned by flake.lock.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
  inputs.nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-unstable,
    }:
    let
      systems = [
        "aarch64-linux"
        "x86_64-linux"
        "aarch64-darwin"
        "x86_64-darwin"
      ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAll (
        pkgs:
        {
          devbox = pkgs.callPackage ./nix/devbox.nix { };
          default = self.packages.${pkgs.stdenv.hostPlatform.system}.devbox;
        }
        // nixpkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "aarch64-linux") {
          devbox-image = self.nixosConfigurations.devbox.config.system.build.googleComputeImage;
          teleport = pkgs.callPackage ./nix/teleport.nix { };
        }
      );

      nixosConfigurations.devbox = nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        specialArgs = { inherit self nixpkgs nixpkgs-unstable; };
        modules = [ ./nix/host.nix ];
      };

      # The security invariants, booted as a VM test (nix/tests/invariants.nix).
      checks = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (system: {
        invariants = import ./nix/tests/invariants.nix {
          pkgs = nixpkgs.legacyPackages.${system};
          inherit self nixpkgs nixpkgs-unstable;
        };
      });

      formatter = forAll (pkgs: pkgs.nixfmt);
    };
}
