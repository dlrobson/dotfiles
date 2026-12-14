_:

{
  imports = [ ../home ];

  home = {
    username = builtins.getEnv "USER";
    homeDirectory = builtins.getEnv "HOME";
  };

  nixpkgs.config.allowUnfree = true;
}
