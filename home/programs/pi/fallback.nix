{
  config,
  lib,
  pkgs,
  ...
}:
let
  # A way in when the installed Pi will not start. What usually breaks is a file
  # this module generates or a package it installs, and repairing that can need
  # a working Pi. This runs the same harness from a throwaway agent directory and
  # a fresh evaluation of nixpkgs-unstable, so none of the generated files, the
  # installed extensions or the npm packages into `<agent-dir>/npm` are read.
  #
  # `auth.json` is the one file copied across: a provider that needs a credential
  # is not what the fallback is for. `--no-auth` leaves it out as well.
  fallback = pkgs.writeShellApplication {
    name = "pi-fallback";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      default_agent_dir=${lib.escapeShellArg config.programs.pi-coding-agent.configDir}

      ${builtins.readFile ./pi-fallback.bash}
    '';
  };
in
{
  config = lib.mkIf config.pi.enable {
    home.packages = [ fallback ];
  };
}
