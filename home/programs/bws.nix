{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.bws;
in
{
  options.bws = {
    enable = lib.mkEnableOption "Bitwarden Secrets Manager CLI";

    accessTokenFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/run/agenix/bws-agent-token";
      description = ''
        Absolute path to a file containing the BWS access token. Must be a
        string, not a path literal, so the path is resolved at runtime and
        the file is never copied into the Nix store.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.accessTokenFile != null;
        message = "bws.enable requires bws.accessTokenFile.";
      }
    ];

    home.packages = lib.optionals (cfg.accessTokenFile != null) [
      (pkgs.writeShellScriptBin "bws" ''
        set -eu
        export BWS_ACCESS_TOKEN="$(${lib.getExe' pkgs.coreutils "cat"} ${lib.escapeShellArg cfg.accessTokenFile})"
        exec ${lib.getExe pkgs.bws} "$@"
      '')
    ];
  };
}
