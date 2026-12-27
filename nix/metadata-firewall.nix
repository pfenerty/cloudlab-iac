# Keep dev, the agent users and Nix's build users away from the GCE metadata
# server. Its token is the VM's own Google identity (devbox@), which every
# identity's Teleport join trusts: with it, any of them could join as any
# agent's bot.
#
#   - dev (UID 2000) and each agent user, by UID: nftables matches only a
#     socket's primary group, and the agents group is a supplementary one.
#     Their rootless Docker's containers run as them too (slirp4netns).
#   - Nix's build users, by their primary group (nixbld): anyone may ask
#     the daemon for a build, and a fixed-output build has the network
#     (lab-xp8).
#
# Root (Teleport, the tbots, devbox-setup) keeps it.
#
# GCE's DNS resolver is the metadata server's address too (port 53), so
# nobody blocked here may ask it directly: systemd-resolved does, as its own
# user, and everyone else asks resolved on 127.0.0.53.
{ config, lib, ... }:
let
  cfg = config.devbox.config;
  uids = [ 2000 ] ++ lib.optionals (cfg != null) (lib.mapAttrsToList (_: a: a.uid) cfg.agents);
  uidSet = "{ ${lib.concatMapStringsSep ", " toString uids} }";
  nixbld = toString config.ids.gids.nixbld;
in
{
  services.resolved.enable = true;

  networking.nftables = {
    enable = true;
    tables.devbox-metadata = {
      family = "inet";
      content = ''
        chain output {
          type filter hook output priority filter; policy accept;
          ip daddr 169.254.169.254 meta skuid ${uidSet} reject
          ip6 daddr fd20:ce::254 meta skuid ${uidSet} reject
          ip daddr 169.254.169.254 meta skgid ${nixbld} reject
          ip6 daddr fd20:ce::254 meta skgid ${nixbld} reject
        }
      '';
    };
  };
}
