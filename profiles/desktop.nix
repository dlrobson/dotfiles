_:

{
  imports = [ ./minimal.nix ];

  # The standalone desktop profile deploys to an Ubuntu GNOME workstation.
  desktop = {
    enable = true;
    gnome.enable = true;
  };

  targets.genericLinux.enable = true;

  # The desktop client, not the daemon: the app bundles and manages its own
  # daemon, so `paseo.enable` stays off here (the consuming deployment decides
  # where the daemon actually runs). Pulls in the Electron build — a
  # several-hundred-MB closure — so drop this line on profiles that do not open
  # the app.
  paseo.desktop.enable = true;
}
