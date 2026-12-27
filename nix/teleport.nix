# Teleport's own release binaries (teleport, tbot, tsh, tctl), at the
# cluster's version: nixpkgs trails it, and a node should match its cluster.
# Pinned by the SHA-256 Teleport publishes next to the tarball. Bump with the
# cluster (var.teleport_version).
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
}:
stdenv.mkDerivation rec {
  pname = "teleport-bin";
  version = "18.11.15";

  src = fetchurl {
    url = "https://cdn.teleport.dev/teleport-v${version}-linux-arm64-bin.tar.gz";
    hash = "sha256-sImaH10WfjH4qauk6xG4FnTu6VsMNQTDd3VoN5IhUu4=";
  };

  nativeBuildInputs = [ autoPatchelfHook ];
  # teleport links libgcc_s (its BPF and PAM parts).
  buildInputs = [ stdenv.cc.cc.lib ];
  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm0755 -t $out/bin teleport tbot tsh tctl
    runHook postInstall
  '';

  meta = {
    platforms = [ "aarch64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    license = lib.licenses.agpl3Plus;
    mainProgram = "teleport";
  };
}
