# weather -- wraps dotfiles/bin/weather so it runs via `nix run .#weather`.
#
# The script stays in dotfiles/bin (single source for the interactive shell
# and this package). writePython3Bin puts `requests` on the interpreter via
# python.withPackages; xdg-utils goes on the wrapper's PATH so
# webbrowser.open() finds xdg-open even from a bare `nix run` environment.
{
  lib,
  python3,
  writers,
  xdg-utils,
}:

let
  # writePython3Bin prepends its own interpreter line; the dotfiles script's
  # shebang would land on line 2 and trip the flake8 check (E265), so drop it.
  script = lib.removePrefix "#!/usr/bin/env python3\n" (
    builtins.readFile ../../../dotfiles/bin/weather
  );
in
writers.writePython3Bin "weather" {
  libraries = [ python3.pkgs.requests ];
  makeWrapperArgs = [
    "--prefix PATH : ${lib.makeBinPath [ xdg-utils ]}"
  ];
} script
