{
  lib,
  pkgs,
  config,
  ...
}:
let
  cfg = config.desktop;
  # A non-NixOS host has no system OpenGL drivers in the Nix store, so GUI
  # apps from nixpkgs go through nixGL.
  wrapGL = pkg: if config.targets.genericLinux.enable then config.lib.nixGL.wrap pkg else pkg;
  gnomeExtensions = with pkgs.gnomeExtensions; [
    alphabetical-app-grid
    quick-settings-audio-devices-hider
  ];
in
{
  imports = [ ./nixgl-pkgs.nix ];

  options.desktop = {
    enable = lib.mkEnableOption "the GUI applications";

    # Declared rather than detected: the session a switch runs from (SSH, tmux,
    # a systemd unit) says nothing about the desktop the user logs in to.
    gnome.enable = lib.mkEnableOption "GNOME extensions and settings";
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        programs = {
          chromium = {
            enable = true;
            package = wrapGL pkgs.brave;
            extensions = [
              { id = "nngceckbapebfimnlniiiahkandclblb"; } # Bitwarden
              { id = "neebplgakaahbhdphmkckjjcegoiijjo"; } # Keepa
              { id = "oignlnnkepbkpfeoajoodmjadeifphop"; } # Post Quantum Cryptography PQC Checker
              { id = "idpbkophnbfijcnlffdmmppgnncgappc"; } # Rakuten
              { id = "nffaoalbilbmmfgbnbgppjihopabppdk"; } # Video Speed Controller
            ];
          };

          ghostty = {
            enable = true;
            package = wrapGL config.unstablePkgs.ghostty;
            settings = {
              theme = "dark:Catppuccin Frappe,light:Catppuccin Latte";
              term = "xterm-ghostty";
            };
          };

          vscode = {
            enable = true;
            package = config.unstablePkgs.vscode;
            profiles.default.extensions =
              with config.unstablePkgs.vscode-extensions;
              [
                ms-vscode-remote.remote-ssh
                mkhl.direnv
                eamodio.gitlens
              ]
              ++ [
                (pkgs.vscode-utils.extensionFromVscodeMarketplace {
                  name = "save-as-root";
                  publisher = "yy0931";
                  version = "1.11.0";
                  sha256 = "sha256-NziiIY/qTFvJMwPoIIu2xLMPL9mn3gB3VSaItHIvfCI=";
                })
                (pkgs.vscode-utils.extensionFromVscodeMarketplace {
                  name = "back-n-forth";
                  publisher = "nick-rudenko";
                  version = "3.1.1";
                  sha256 = "sha256-yircrP2CjlTWd0thVYoOip/KPve24Ivr9f6HbJN0Haw=";
                })
              ];
          };
        };
      }

      (lib.mkIf cfg.gnome.enable {
        home.packages = gnomeExtensions;

        dconf = {
          enable = true;
          settings = {
            "org/gnome/shell" = {
              disable-user-extensions = false;
              enabled-extensions = map (ext: ext.extensionUuid) gnomeExtensions;
              disabled-extensions = [ ];
            };
            "org/gnome/settings-daemon/plugins/media-keys" = {
              terminal = lib.hm.gvariant.mkArray lib.hm.gvariant.type.string [ ];
              custom-keybindings = [
                "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/"
              ];
            };
            "org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0" = {
              binding = "<Primary><Alt>t";
              command = "${config.home.profileDirectory}/bin/ghostty";
              name = "open-terminal";
            };
          };
        };
      })

      # KMonad remaps the ThinkPad keyboard. On NixOS the system configuration
      # owns keyboard remapping instead.
      (lib.mkIf config.targets.genericLinux.enable {
        home.packages = with pkgs; [ kmonad ];

        home.file.".config/thinkpad.kbd".source = ../../kmonad/thinkpad.kbd;

        systemd.user.services.kmonad-mapping = {
          Unit.Description = "Start KMonad with custom mapping";
          Service = {
            ExecStart = "${pkgs.kmonad}/bin/kmonad %h/.config/thinkpad.kbd";
            Restart = "on-failure";
          };
          Install.WantedBy = [ "default.target" ];
        };
      })
    ]
  );
}
