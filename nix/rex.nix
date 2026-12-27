# Rex, for dev: its release binary, pinned to a version and the SHA-256 of
# the stable channel's arm64 archive
# (https://blob.superlogical.com/api/releases/rex/stable). scripts/update-pins
# bumps the boot script's copy of these; keep them in step until the cut-over.
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
}:
stdenv.mkDerivation rec {
  pname = "rex";
  version = "1.0.1";
  commit = "fd6318a2a8b1aeb29f554dc25d55aaaa8febbdb0";

  src = fetchurl {
    url = "https://blob.superlogical.com/download/rex/stable/${commit}/rex-linux-arm64.tar.gz";
    hash = "sha256-hmj5qJXEROGMbfgwlOKQzbkgxa58vJLrTT4S/BDQXOo=";
  };
  sourceRoot = ".";

  nativeBuildInputs = [ autoPatchelfHook ];
  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm0755 rex $out/bin/rex
    ln -s rex $out/bin/rex-open
    runHook postInstall
  '';

  meta = {
    platforms = [ "aarch64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    license = lib.licenses.unfree;
    mainProgram = "rex";
  };
}
