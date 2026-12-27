# The devbox tool (cmd/devbox): the Mac's CLI, and on the box the multi-call
# binary behind every on-box helper (internal/box).
{
  lib,
  buildGoModule,
  go_1_26,
}:
(buildGoModule.override { go = go_1_26; }) {
  pname = "devbox";
  version = "0-unstable";

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../go.mod
      ../go.sum
      ../cmd
      ../internal
    ];
  };

  vendorHash = "sha256-95yli4s5UKYMH1mtYIshFbC4i4r1wuicX4wPlv6DDDE=";
  subPackages = [ "cmd/devbox" ];
  env.CGO_ENABLED = "0";
  ldflags = [
    "-s"
    "-w"
  ];

  meta.mainProgram = "devbox";
}
