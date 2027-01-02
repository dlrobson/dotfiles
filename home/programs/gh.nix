{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.gh;
  ghPackage =
    if cfg.tokenFile == null then
      pkgs.gh
    else
      pkgs.writeShellScriptBin "gh" ''
        set -eu
        export GH_TOKEN="$(${lib.getExe' pkgs.coreutils "cat"} ${lib.escapeShellArg cfg.tokenFile})"
        exec ${lib.getExe pkgs.gh} "$@"
      '';
in
{
  options.gh.tokenFile = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "/run/agenix/server/github-token";
    description = ''
      Absolute path to a file containing the GitHub token gh reads as
      `GH_TOKEN`. Must be a string, not a path literal, so the path is resolved
      at runtime and the file is never copied into the Nix store. When set, gh
      runs through a wrapper so it never consults the system credential store.
    '';
  };

  config.home.packages = [ ghPackage ];
}
