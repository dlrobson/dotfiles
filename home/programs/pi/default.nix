{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.pi;
  sources = import ../../../pins.nix;
  jsonFormat = pkgs.formats.json { };

  # `programs.pi-coding-agent` owns the agent directory and exports
  # `PI_CODING_AGENT_DIR` when a consumer moves it, so the files this module
  # still writes there follow that option rather than restating the default.
  configDir = config.programs.pi-coding-agent.configDir;

  # Skills this repo ships are authored under `home/agents/skills/`, shared
  # with Claude Code, and built into self-contained directories here;
  # `home.file` symlinks each into `<agent-dir>/skills/` below.
  authoredSkillsDir = ../../agents/skills;

  # Read back from the merged option, so a consumer's override is the build
  # whose docs are linked.
  piPackage = config.programs.pi-coding-agent.package;

  # The docs bundled with the exact Pi build this repo installs. Linking them
  # into a skill as `pi-docs/` keeps the guidance in step with the harness it
  # describes, rather than vendoring a copy that drifts on every pi update.
  # Named away from `references/` so an authored skill can still ship its own.
  piDocs = "${piPackage}/lib/node_modules/pi-monorepo/docs";

  # Sourced before every Bash command (`shellCommandPrefix`), so each one runs
  # in its directory's direnv environment. Pi starts every command in a fresh
  # shell at the session's working directory, so nothing carries over between
  # commands. direnv logs every load to stderr, and each tool result would carry
  # that into the context, so stderr is shown only when the export fails —
  # e.g. a blocked `.envrc`, which explains why the project's tools are missing.
  direnvPrefix = pkgs.writeText "pi-direnv-prefix.bash" ''
    __pi_direnv_err=$(mktemp)
    if __pi_direnv_env=$(${lib.getExe config.programs.direnv.package} export bash 2>"$__pi_direnv_err"); then
      eval "$__pi_direnv_env"
    else
      cat "$__pi_direnv_err" >&2
    fi
    rm -f "$__pi_direnv_err"
    unset __pi_direnv_err __pi_direnv_env
  '';

  # Pi takes a lock on auth.json through its *resolved* path (proper-lockfile
  # without `realpath: false`, since 1.5.2), so a symlink into the read-only
  # store makes every credential read fail with EROFS when Pi tries to create
  # `<store-path>.lock` beside it. The generated file stays in the store, but
  # activation installs a real copy rather than linking it.
  authFile = jsonFormat.generate "pi-auth.json" {
    ${cfg.provider} = {
      type = "api_key";
      key = cfg.auth;
    };
  };

  mkSkill =
    name:
    pkgs.runCommand "pi-skill-${name}" { } ''
      mkdir -p "$out"
      cp -r ${authoredSkillsDir}/${name}/. "$out/"
      ln -s ${piDocs} "$out/pi-docs"
    '';

  authoredSkills = lib.mapAttrs (name: _: mkSkill name) (
    lib.filterAttrs (_: type: type == "directory") (builtins.readDir authoredSkillsDir)
  );

  # Third-party skills, linked straight from their pins. Pi stops descending at
  # the first directory holding `SKILL.md`, so anything a skill ships below its
  # root (`agents-md` keeps eval fixtures with their own `SKILL.md` files there)
  # is never discovered as a separate skill.
  vendoredSkills = {
    # Audits and refactors AGENTS.md files against the repo: verifies commands
    # and paths, holds a size budget, and cuts lines that prevent no mistake.
    agents-md = "${sources.mblode-agent-skills}/skills/agents-md";
  };

  # Authored and vendored skills plus whatever a consuming deployment adds.
  # Merged rather than replaced so a consumer cannot drop the shared ones by
  # setting the option. Each is symlinked into Pi's conventional `<agent-dir>/skills/`,
  # which makes `home.file` the GC root of the generation, rather than listing
  # store paths in `settings.json`.
  allSkills = authoredSkills // vendoredSkills // cfg.skills;

  # Agent definitions for the `pi-subagents` extension, authored under
  # `./subagents/` as flat Markdown files. Flat rather than a directory per
  # agent, so unlike skills they need no build step to become self-contained —
  # `home.file` symlinks each into `<agent-dir>/agents/`, the user-level scope
  # pi-subagents scans.
  authoredAgentsDir = ./subagents;

  authoredAgents =
    lib.mapAttrs'
      (name: _: lib.nameValuePair (lib.removeSuffix ".md" name) (authoredAgentsDir + "/${name}"))
      (
        lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".md" name) (
          builtins.readDir authoredAgentsDir
        )
      );

  # Same merge rule as skills, for the same reason.
  allAgents = authoredAgents // cfg.agents;

  # MCP servers this repo ships, always present in `mcp.json`. `mcp-nixos` is
  # the same server `claude.nix` gives Claude Code, taken from nixpkgs rather
  # than launched through `uvx`, so it needs no `uv`, Python or network at
  # runtime and no `PATH` entry — the store path is the command. Unstable,
  # like Pi itself: the server moves quickly and the stable channel lags it by a
  # major version.
  #
  # `direct` exposure declares its two tools (`nix`, `nix_versions`) to the
  # model like built-ins, so it needn't go through `codemode` to look up an
  # option or package — which this repo's own rules ask for before editing nix.
  authoredMcpServers = {
    nixos = {
      command = lib.getExe config.unstablePkgs.mcp-nixos;
      description = "Search NixOS, Home Manager and nix-darwin options, Nixpkgs packages and package versions";
      exposure = "direct";
    };
  };

  # One Gmail server per account label, so `personal` and `work` sign in
  # separately: Pi keys OAuth credentials by server name and URL. `v1self` is
  # Google's endpoint for clients without MCP form elicitation, which Pi does
  # not implement; `/mcp/v1` would fail on the first approval-requiring tool.
  gmailMcpServers = lib.optionalAttrs cfg.gmail.enable (
    lib.listToAttrs (
      map (
        account:
        lib.nameValuePair "gmail-${account}" {
          url = "https://gmailmcp.googleapis.com/mcp/v1self";
          description = "Search, read, and draft Gmail messages";
          exposure = "deferred";
          oauth = {
            inherit (cfg.gmail) clientId clientSecret;
            callbackPort = 8765;
            # Compose also permits sending; modify allows moving, labelling and
            # trashing threads. A job's `tools` allowlist is the way to keep an
            # unattended run to reading and drafts only.
            scope = "https://www.googleapis.com/auth/gmail.readonly https://www.googleapis.com/auth/gmail.compose https://www.googleapis.com/auth/gmail.modify";
          };
        }
      ) cfg.gmail.accounts
    )
  );

  # Merged recursively, unlike skills and agents, so a consumer can adjust a
  # shipped server (`pi.mcpServers.nixos.enabled = false`) without restating
  # its `command`.
  allMcpServers = lib.recursiveUpdate (authoredMcpServers // gmailMcpServers) cfg.mcpServers;

  # Pi only accepts server names made of letters, digits, `_` and `-`.
  badMcpNames = lib.filter (name: builtins.match "[A-Za-z0-9_-]+" name == null) (
    lib.attrNames allMcpServers
  );
in
{
  imports = [
    ./fallback.nix
    ./jobs.nix
  ];

  options.pi = {
    # Off by default so a consuming deployment opts in, matching
    # `claude.enable`. Declared here and never assigned in
    # `home/default.nix`, so a consumer sets it plainly without needing
    # `mkForce` to override anything.
    enable = lib.mkEnableOption "pi";

    # No defaults for the next three: each names a provider or a credential,
    # and a shared dotfiles repo doesn't know which subscription a given machine
    # pays for. Left null the corresponding key is omitted from the generated
    # JSON rather than asserted, so enabling pi never obliges a consumer to
    # configure a provider it doesn't want.
    provider = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "opencode-go";
      description = ''
        Provider to start on, written as `defaultProvider` in settings.json.
        Any of Pi's built-in providers works; `/login` and `/model` switch
        between them interactively.

        Anthropic prohibits third-party harnesses from using Claude Pro/Max
        OAuth (https://code.claude.com/docs/en/legal-and-compliance), so Pi
        cannot spend a Claude subscription either — hence a separate
        subscription-backed provider such as OpenCode's `opencode-go`.
      '';
    };

    model = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "deepseek-v4.1-flash";
      description = ''
        Model ID to start on, written as `defaultModel` in settings.json. A
        bare model ID, not `provider/model` — the provider is
        {option}`pi.provider`'s half of the pair, and Pi splits the two.
      '';
    };

    auth = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "!cat /run/agenix/opencode-go";
      description = ''
        Shell command whose standard output is the API key, written to
        {file}`auth.json` under {option}`pi.provider`. Pi runs it when the key
        is first needed and caches the result for the process lifetime.

        The `!` prefix is Pi's own credential-command syntax
        (https://pi.dev/docs/latest/providers), and it exists precisely so a
        secret manager can supply the key without it ever being resolved to
        disk. Pointing it at an agenix-decrypted file keeps the secret out of
        the world-readable Nix store while leaving nothing in this repo to
        decrypt — the same split `paseo.environmentFile` already uses.

        Note the failure mode is quiet: empty output, a timeout, or a nonzero
        exit leaves the key unresolved until Pi restarts, rather than reporting
        a missing file. A `/run` path is gone after every reboot until the
        secret service runs again.
      '';
    };

    context = lib.mkOption {
      type = lib.types.either lib.types.lines lib.types.path;
      default = ../../agents/rules.md;
      defaultText = lib.literalExpression "home/agents/rules.md";
      description = ''
        Global rules written to {file}`AGENTS.md` in Pi's agent directory,
        which Pi loads for every working directory. Either inline text or a
        path to a file.

        Defaults to the shared {file}`home/agents/rules.md` — the same rules Claude
        Code uses — so no harness owns the source. Override it to give Pi its
        own.
      '';
      example = lib.literalExpression "./AGENTS.md";
    };

    # Authored skills in this repo are wired by the module itself (see
    # `authoredSkills` above); this option is the extension point for a
    # consuming deployment's own skills. Values are merged with the shipped
    # ones rather than replacing them.
    skills = lib.mkOption {
      type = lib.types.attrsOf (lib.types.either lib.types.package lib.types.path);
      default = { };
      example = {
        pdf-tools = ./skills/pdf-tools;
      };
      description = ''
        User-level skills to install, keyed by a local identifier. Pi derives
        the real skill name from each directory's `SKILL.md`, so the key only
        names the entry here.

        Each value is a directory containing `SKILL.md` — a path in a consuming
        repo or a derivation producing one. Symlinked into
        {file}`<agent-dir>/skills/`, Pi's conventional skill directory, so Pi
        discovers it through its normal discovery rather than through a
        settings key.
      '';
    };

    # Authored agents in this repo are wired by the module itself (see
    # `authoredAgents` above); this option is the extension point for a
    # consuming deployment's own agents. Values are merged with the shipped
    # ones rather than replacing them.
    agents = lib.mkOption {
      type = lib.types.attrsOf (lib.types.either lib.types.package lib.types.path);
      default = { };
      example = {
        security-reviewer = ./agents/security-reviewer.md;
      };
      description = ''
        Agent definitions for Pi's subagent extension, keyed by the runtime
        name and written without the `.md` suffix — the module adds it.

        Each value is a Markdown file with YAML frontmatter, either a path in a
        consuming repo or a derivation producing one, symlinked into
        {file}`<agent-dir>/agents/`, the user-level scope `pi-subagents` scans.
        The `pi-subagents` package is installed alongside `pi-web-access`, so
        the extension is present wherever this module is enabled.
      '';
    };

    packages = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "npm:@cortexkit/pi-anthropic-auth@2.2.4" ];
      description = ''
        Extra Pi package specs, appended to the ones this module ships
        (`pi-web-access`, `pi-subagents`) in the `packages` key of
        settings.json. Pin a version: Pi reinstalls when the spec changes.
        `settings.json` is a read-only symlink, so `pi install` fails; add
        packages here instead.
      '';
    };

    # Written verbatim to `mcp.json` rather than modelled as a submodule: Pi
    # owns that schema (stdio vs HTTP, `oauth`, `exposure`, ...) and extends
    # it between releases, so a typed copy here would only lag behind it.
    # Pi itself validates entries and reports bad ones at startup.
    mcpServers = lib.mkOption {
      type = lib.types.attrsOf jsonFormat.type;
      default = { };
      example = lib.literalExpression ''
        {
          filesystem = {
            command = "npx";
            args = [ "-y" "@modelcontextprotocol/server-filesystem" "." ];
          };
          docs = {
            url = "https://example.com/mcp";
            headers.Authorization = "!echo Bearer $(cat /run/agenix/docs-token)";
          };
          sentry.url = "https://mcp.sentry.dev/mcp";
        }
      '';
      description = ''
        MCP servers to connect, keyed by server name and written as the
        `mcpServers` object of {file}`mcp.json` in Pi's agent directory. Each
        value is an entry in Pi's own format (https://pi.dev/docs/latest/mcp):
        `command`/`args`/`env` for a stdio server, or `url`/`headers`/`oauth`
        for a streamable-HTTP one, plus `exposure`, `enabled` and the rest.

        Server names may contain only letters, digits, `_` and `-`.

        This module always ships a `nixos` server (`mcp-nixos`, from nixpkgs)
        and merges these entries over it recursively, so it cannot be dropped
        by setting this option. Adjust it by name, e.g.
        `pi.mcpServers.nixos.enabled = false;` to turn it off.

        The generated file lives in the world-readable Nix store, so never put
        a secret in a value. `env` and `headers` values accept `''${VAR}`
        references and `!command` (the whole value must be the command), the
        same credential syntax as {option}`pi.auth` — point it at an
        agenix-decrypted file, e.g. `"!cat /run/agenix/docs-token"`.

        OAuth servers need no credentials here (`sentry.url` above), but
        signing in is a one-off imperative step, `pi mcp login <server>`. Pi
        stores the resulting tokens in {file}`mcp-auth.json`, which this module
        does not manage because Pi rewrites it on every token refresh.

        {file}`mcp.json` is a read-only symlink, so `pi mcp add`/`remove` and
        the exposure and enable toggles in `/mcp` fail rather than drift from
        what is declared here. Change servers through this option.
      '';
    };

    gmail = {
      enable = lib.mkEnableOption "Gmail MCP servers for Pi";

      accounts = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [
          "personal"
          "work"
        ];
        description = ''
          Account labels, each becoming a server named `gmail-<label>` that
          signs in with its own Google account. Labels become part of a Pi
          server name, so use only letters, digits, `_` and `-`.

          After enabling and applying the configuration, sign each one in
          once with `pi mcp login gmail-<label>`.
        '';
      };

      clientId = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "1234567890-abc.apps.googleusercontent.com";
        description = ''
          Google Cloud OAuth 2.0 client ID, with "Use this client for an
          AI-powered agent" selected. Google requires a pre-registered client
          for the Workspace MCP servers, so Pi's dynamic registration cannot
          be used.
        '';
      };

      clientSecret = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "!cat /run/agenix/google-oauth-client-secret";
        description = ''
          OAuth client secret, as a credential command like
          {option}`pi.auth` so it never enters the world-readable Nix store.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.auth == null || cfg.provider != null;
        message = ''
          pi.auth is set to a credential command but pi.provider is null, so
          there is no provider to file it under in auth.json. Set
          `pi.provider`, or clear `pi.auth` to authenticate some other way.
        '';
      }
      {
        # Pi skips an invalid entry and only says so at startup, so a bad name
        # would otherwise surface as a server that is silently missing.
        assertion = badMcpNames == [ ];
        message = ''
          pi.mcpServers has server names Pi rejects: ${lib.concatStringsSep ", " badMcpNames}.
          Names may contain only letters, digits, `_` and `-`.
        '';
      }
      {
        assertion = !cfg.gmail.enable || cfg.gmail.accounts != [ ];
        message = "pi.gmail.enable is set but pi.gmail.accounts is empty.";
      }
      {
        assertion = !cfg.gmail.enable || cfg.gmail.clientId != null;
        message = "pi.gmail.enable is set but pi.gmail.clientId is null.";
      }
      {
        assertion = !cfg.gmail.enable || cfg.gmail.clientSecret != null;
        message = "pi.gmail.enable is set but pi.gmail.clientSecret is null.";
      }
    ];

    # The harness install, `settings.json` and `AGENTS.md` belong to
    # `programs.pi-coding-agent`: it owns the agent directory layout. The files
    # this module still writes there — credentials, MCP config, skills, agents,
    # jobs — are the ones with no upstream option.
    programs.pi-coding-agent = {
      enable = true;
      # The 26.11 release branch trails nixpkgs-unstable, and the harness's CLI
      # grows the flags the job scripts pass (e.g. `--thinking max`) before a
      # release branch catches up.
      package = config.unstablePkgs.pi-coding-agent;
      inherit (cfg) context;

      # Unlike provider and model, these are preferences that apply whether or
      # not either is configured, so they are never gated behind those keys.
      settings = {
        # Flicker-free alt-screen renderer, matching `tui = "fullscreen"` in
        # `claude.nix`.
        tuiMode = "fullscreen";
        # Hide reasoning blocks in the transcript. Reasoning still runs — this
        # only stops it being rendered, and `/thinking` can reveal the level.
        hideThinkingBlock = true;
        # Matches the direnv hooks in `claude.nix`; see `direnvPrefix`.
        shellCommandPrefix = ". ${direnvPrefix}";
        # Web search/fetch, GitHub cloning, PDF and video extraction. The
        # version comes from the `pi-web-access` npins pin, so `update-pins`
        # bumps it (and its hash) without editing this file; Pi compares the
        # installed version against this spec and reinstalls when it changes.
        # `removePrefix` drops the pin's leading `v` (tag `v0.35.0` -> npm
        # `0.35.0`). Pi installs the package into `<agent-dir>/npm` on first
        # start, not into the store.
        #
        # `pi-subagents` supplies the `subagent` tool that the
        # `reviewing-changes` skill dispatches its passes to, and the
        # `<agent-dir>/agents/` scope those pass definitions are installed
        # into. Both pins are GitHub releases whose tags match their npm
        # versions, so neither needs a hand-maintained hash.
        packages = [
          "npm:pi-web-access@${lib.removePrefix "v" sources.pi-web-access.version}"
          "npm:pi-subagents@${lib.removePrefix "v" sources.pi-subagents.version}"
        ]
        ++ cfg.packages;
      }
      // lib.optionalAttrs (cfg.provider != null) { defaultProvider = cfg.provider; }
      // lib.optionalAttrs (cfg.model != null) { defaultModel = cfg.model; };
    };

    home = {
      file = {
        # Forced for the same reason as auth.json: Pi owns this file too (`pi mcp
        # add` and the `/mcp` toggles write to it), so a real file left by one of
        # those would otherwise block re-linking. Only the user-level file is
        # generated — Pi's docs keep servers with credentials out of the project
        # `.pi/mcp.json`.
        "${configDir}/mcp.json" = {
          force = true;
          source = jsonFormat.generate "pi-mcp.json" { mcpServers = allMcpServers; };
        };
        # Backs the "Worktrees" rule in `home/agents/rules.md`. The rule is prose a
        # model can ignore; this is the `tool_call` gate that asks the user
        # before a worktree-creating call and blocks on a no. Paseo renders the
        # prompt as a permission request, so an agent it launches still asks a
        # person instead of failing silently.
        "${configDir}/extensions/worktree-approval.ts".source = ./extensions/worktree-approval.ts;
      }
      // lib.mapAttrs' (
        name: skill: lib.nameValuePair "${configDir}/skills/${name}" { source = skill; }
      ) allSkills
      // lib.mapAttrs' (
        name: agent: lib.nameValuePair "${configDir}/agents/${name}.md" { source = agent; }
      ) allAgents;

      # See `authFile` above for why this is a copy instead of a `home.file`
      # symlink. `mv` replaces the destination rather than writing through it, so
      # the first activation also replaces any old store symlink, and an
      # interrupted activation cannot leave a partial auth.json behind. Pi owns
      # the file (`/login` and `/logout` rewrite it), so each activation restores
      # the declared credential command.
      activation = lib.optionalAttrs (cfg.auth != null) {
        piAuth = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          $DRY_RUN_CMD install -m 600 ${authFile} "${configDir}/auth.json.tmp"
          $DRY_RUN_CMD mv -f "${configDir}/auth.json.tmp" "${configDir}/auth.json"
        '';
      };
    };

    programs.fish = {
      # Benchmark scores from https://artificialanalysis.ai (Intelligence
      # Index | cost per task, evaluated with fallback enabled). Lives here
      # rather than fish.nix since the `pi` binary these abbreviations invoke
      # is only on PATH when Pi is enabled.
      shellAbbrs = {
        # AA: 34 | $0.05/task
        claude-haiku-medium = "pi --model claude-haiku-5-5 --thinking medium";
        # AA: 43 | $0.21/task
        claude-haiku-max = "pi --model claude-haiku-5-5 --thinking max";
        # AA: 47 | $0.88/task
        claude-sonnet-high = "pi --model claude-sonnet-5-5 --thinking high";
        # AA: 51 | $1.34/task
        claude-opus-medium = "pi --model claude-opus-5-5 --thinking medium";
        # AA: 54 | $1.82/task
        claude-opus-high = "pi --model claude-opus-5-5 --thinking high";
        # AA: 56 | $3.46/task
        claude-opus-xhigh = "pi --model claude-opus-5-5 --thinking xhigh";
      };
    };
  };
}
