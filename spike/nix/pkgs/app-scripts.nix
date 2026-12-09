# vxsuite-complete-system's app-scripts (run by the backends via sudo), with a
# fixed PATH since NixOS has no /usr/bin.
{
  lib,
  stdenvNoCC,
  src,
  makeWrapper,
  coreutils,
  pulseaudio,
  util-linux,
}:
stdenvNoCC.mkDerivation {
  pname = "vx-app-scripts";
  version = "0";
  inherit src;

  nativeBuildInputs = [ makeWrapper ];
  dontBuild = true;

  installPhase = ''
    mkdir -p $out
    for f in pactl.sh paplay.sh; do
      install -m555 app-scripts/$f $out/$f
      wrapProgram $out/$f --set PATH "${
        lib.makeBinPath [
          coreutils
          pulseaudio
          util-linux
        ]
      }:/run/wrappers/bin"
    done
  '';
}
