{
  config,
  lib,
  pkgs,
  ...
}:

{
  # The login shell stays bash and only interactive shells hand over to fish:
  # VS Code Remote-SSH hangs when the login shell is fish
  # (microsoft/vscode-remote-release#2509).
  programs.bash = {
    enable = true;
    initExtra = ''
      if [[ $(${pkgs.procps}/bin/ps --no-header --pid=$PPID --format=comm) != "fish" && -z ''${BASH_EXECUTION_STRING} ]]
      then
        shopt -q login_shell && LOGIN_OPTION='--login' || LOGIN_OPTION=""
        exec ${lib.getExe config.programs.fish.package} $LOGIN_OPTION
      fi
    '';
  };
}
