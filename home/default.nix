{
  lib,
  config,
  ...
}:
with lib;
let
  cfg = config.home-manager-configuration;
  constants = import ../modules/common/constants.nix { inherit lib; };
in
{
  imports = [
    ./programs
    ./desktop
    ../modules/common/unstable-pkgs.nix
  ];

  options.home-manager-configuration = {
    enable = mkEnableOption "enable home-manager configuration";

    profile = mkOption {
      type = types.enum constants.profiles.options;
      description = ''
        Configuration profile to use:
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (name: desc: "- ${name}: ${desc}") constants.profiles.descriptions
        )}
      '';
      inherit (constants.profiles) default;
    };

    username = mkOption {
      type = types.str;
      description = ''
        The username of the user to manage.
        This is usually the same as the current user.
      '';
    };
    homeDirectory = mkOption {
      type = types.str;
      description = ''
        The home directory of the user to manage.
        This is usually the same as the current user's home directory.
      '';
    };

    gcDates = mkOption {
      type = types.str;
      default = "weekly";
      description = ''
        systemd.time(7) calendar expression for when this user's old
        home-manager generations are collected. Reaching the timer at all needs
        this user's systemd manager, so a host nobody is logged in to needs
        `loginctl enable-linger`.
      '';
    };

    gcOlderThan = mkOption {
      type = types.strMatching "[0-9]+d";
      default = "30d";
      description = ''
        How old a generation has to be for `gcDates` to collect it, in the
        `--delete-older-than` period Nix accepts — days only, which is why the
        type is `[0-9]+d` rather than any `systemd.time` string: `2w`, `12h` and
        a bare `7` are all rejected at run time with "invalid number of days
        specifier". 30 days is the window in which `home-manager --rollback` is
        still worth having.
      '';
    };
  };

  config = mkIf cfg.enable {
    home = {
      inherit (cfg) username homeDirectory;
      stateVersion = "25.11";
    };

    # Generations live in `~/.local/state/nix/profiles/home-manager-*`, outside
    # the per-user directory a root-run `nix.gc` walks, so this user needs a
    # collector of its own. `persistent` catches up on a laptop that was off at
    # the scheduled hour.
    nix.gc = {
      automatic = true;
      dates = cfg.gcDates;
      options = "--delete-older-than ${cfg.gcOlderThan}";
      persistent = true;
    };

    home-manager-desktop-configuration.enable = cfg.profile == "desktop";
    home-manager-desktop-configuration.homeDirectory = cfg.homeDirectory;
    # `desktop` means "install the GUI applications", so it merely seeds these.
    # `mkDefault` keeps a consumer free to disagree without `mkForce`: a host
    # can want the GUI apps but not an agent harness, or Claude Code on a
    # `minimal` account. See `claude.nix` for what `claude.enable` gates — the
    # package, settings and fish abbreviations are all behind it.
    claude.enable = mkDefault (cfg.profile == "desktop");
  };
}
