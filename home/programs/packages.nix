{ pkgs, ... }:
{
  home = {
    packages = with pkgs; [
      bat
      fd
      fzf
      git-lfs
      htop
      jq
      less
      nixd
      nodejs_24
      ripgrep
    ];
  };
}
