{
  config,
  lib,
  ...
}:
let
  # Skills no harness owns. Everything under this directory is installed at
  # `~/.agents/skills/`, the Agent Skills user root that Pi and the DeepSeek
  # Harness both scan themselves. Claude Code does not read that root, so
  # `claude.nix` links the same directories into `~/.claude/skills/`.
  #
  # Pi-only skills stay in `./pi/skills/`: they need its agent directory or its
  # `pi-docs/` copy of the docs.
  skillsDir = ./agent-skills;

  skills = lib.mapAttrs' (
    name: _:
    lib.nameValuePair "${config.home.homeDirectory}/.agents/skills/${name}" {
      source = skillsDir + "/${name}";
    }
  ) (lib.filterAttrs (_: type: type == "directory") (builtins.readDir skillsDir));
in
{
  home.file = skills;
}
