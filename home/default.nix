{
  lib,
  ...
}:
let
  removed =
    name: instructions: lib.mkRemovedOptionModule [ "home-manager-configuration" name ] instructions;
in
{
  imports = [
    ./programs
    ./desktop
    ../modules/common/private.nix
    ../modules/common/unstable-pkgs.nix

    (removed "enable" "Importing this module is the opt-in; remove the definition.")
    (removed "profile" ''
      Set `desktop.enable = true;` for the desktop profile, and
      `desktop.gnome.enable` and `targets.genericLinux.enable` as the host needs.
    '')
    (removed "username" "Set `home.username` instead.")
    (removed "homeDirectory" "Set `home.homeDirectory` instead.")
    (removed "gcDates" "Set `nix.gc.dates` instead.")
    (removed "gcOlderThan" ''Set `nix.gc.options = "--delete-older-than <n>d";` instead.'')
  ];

  home.stateVersion = "25.11";

  # Generations live in `~/.local/state/nix/profiles/home-manager-*`, outside
  # the per-user directory a root-run `nix.gc` walks, so this user needs a
  # collector of its own. Reaching the timer needs this user's systemd manager,
  # so a host nobody is logged in to needs `loginctl enable-linger`.
  # `persistent` catches up on a laptop that was off at the scheduled hour.
  # 30 days is the window in which `home-manager --rollback` is still worth
  # having. Defaults, so a consumer's plain definition wins.
  nix.gc = {
    automatic = lib.mkDefault true;
    dates = lib.mkDefault "weekly";
    options = lib.mkDefault "--delete-older-than 30d";
    persistent = lib.mkDefault true;
  };
}
