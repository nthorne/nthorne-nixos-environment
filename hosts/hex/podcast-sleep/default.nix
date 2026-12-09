{ pkgs, ... }:
let
  python = pkgs.python3.withPackages (_: [ ]);
in
pkgs.writeShellApplication {
  name = "podcast-sleep";
  runtimeInputs = [
    python
    pkgs.ffmpeg
    pkgs.curl
    pkgs.coreutils
  ];
  # The script is single-file and stdlib-only, so it runs straight from the
  # store path without an install step.
  text = ''
    exec ${python}/bin/python3 ${./podcast_sleep.py} "$@"
  '';
}
