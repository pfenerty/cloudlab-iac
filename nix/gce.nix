# GCE's disk names (/dev/disk/by-id/google-<device-name>) on C4A.
#
# nixpkgs' google-guest-configs is from 2021. Its google_nvme_id can't read
# the device name from Hyperdisk's NVMe namespace on C4A: the boot disk gets
# a generic google-nvme_card-pd link and the data disk none, so
# /dev/disk/by-id/google-data never appears. The current release's script
# and rules do; they replace those two files (pinned by hash), and the rest
# of the package (network and sysctl config) stays as nixpkgs has it.
{ ... }:
{
  nixpkgs.overlays = [
    (final: prev: {
      google-guest-configs = prev.google-guest-configs.overrideAttrs (old: {
        # The new script uses awk.
        binDeps = "${old.binDeps}:${final.lib.makeBinPath [ final.gawk ]}";
        postPatch = old.postPatch + ''
          cp ${
            final.fetchurl {
              url = "https://raw.githubusercontent.com/GoogleCloudPlatform/guest-configs/20261217.00/src/lib/udev/google_nvme_id";
              hash = "sha256-+1D7YhzW6Yfa2hdwwVUcs/Gh5KEBeHK+fDGiKpNnflo=";
            }
          } src/lib/udev/google_nvme_id
          cp ${
            final.fetchurl {
              url = "https://raw.githubusercontent.com/GoogleCloudPlatform/guest-configs/20261217.00/src/lib/udev/rules.d/65-gce-disk-naming.rules";
              hash = "sha256-f0wJ4M829XT7O8A7UcGOkF5bj1tHQpVUiibJ3S5S3uM=";
            }
          } src/lib/udev/rules.d/65-gce-disk-naming.rules
          chmod u+w src/lib/udev/google_nvme_id src/lib/udev/rules.d/65-gce-disk-naming.rules
          chmod +x src/lib/udev/google_nvme_id
          substituteInPlace src/lib/udev/google_nvme_id \
            --replace-fail /usr/sbin/nvme ${final.nvme-cli}/bin/nvme
          substituteInPlace src/lib/udev/rules.d/65-gce-disk-naming.rules \
            --replace-fail 'IMPORT{program}="google_nvme_id' "IMPORT{program}=\"$out/lib/udev/google_nvme_id" \
            --replace-fail '"/bin/sh -c' '"${final.runtimeShell} -c'
        '';
      });
    })
  ];
}
