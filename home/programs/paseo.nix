{
  config,
  lib,
  pkgs,
  ...
}:
let
  sources = import ../../pins.nix;
  cfg = config.paseo;

  # The patched build, shared by every consumer — the NixOS server enables
  # this module rather than carrying its own copy — for two reasons:
  #
  # 1. The node-pty native addon is missing from the traced output, so the
  #    daemon dies at startup with "Failed to load native module: pty.node".
  #    nft can't trace it (it's loaded via a runtime-computed path) and
  #    upstream's scripts/trace-daemon.mjs pins it to the *root*
  #    `node_modules/node-pty/prebuilds/<plat>/pty.node`, but npm nests
  #    node-pty under packages/server/node_modules in this workspace, so the
  #    glob matches nothing. Copy the nested package in ourselves — postInstall
  #    runs before fixupPhase, so autoPatchelfHook still patches the addon.
  # 2. Upstream builds its npm deps with fetchNpmDeps, a fixed-output
  #    derivation that needs an output hash. That hash is unusable here: it
  #    depends on the nixpkgs revision, and upstream's nix/npm-deps.hash is
  #    only refreshed by a bot commit *after* the release tag is cut, so the
  #    tagged hash is always stale. importNpmLock needs no output hash — it
  #    fetches each package individually, verified by the integrity hashes in
  #    package-lock.json — so bumping the paseo pin in npins is the only manual
  #    step. Upstream's package.nix takes `buildNpmPackage` as an argument, so
  #    wrap it to swap the dependency source rather than patch the derivation.

  # npm requires an override to carry the same spec as the direct dependency it
  # overrides, and rejects the pair otherwise:
  #
  #   Override for react-dom@file:/nix/store/… conflicts with direct dependency
  #
  # importNpmLock rewrites every direct dependency in package.json to a `file:`
  # store path, so a package.json that also overrides one of its own
  # dependencies can never install. paseo 0.14.0 does exactly that
  # (devDependencies.react-dom and overrides.react-dom). The override's job —
  # one version across the workspace — is already done by package-lock.json,
  # whose every entry importNpmLock pins to a store path, so dropping the
  # colliding overrides leaves the resolved graph unchanged.
  npmPackage =
    src:
    let
      package = lib.importJSON (src + "/package.json");
      direct = lib.attrNames (
        (package.dependencies or { })
        // (package.devDependencies or { })
        // (package.optionalDependencies or { })
      );
    in
    package
    // lib.optionalAttrs (package ? overrides) {
      overrides = builtins.removeAttrs package.overrides direct;
    };

  # importNpmLock rewrites only the root package.json. A workspace manifest
  # that declares a dependency as a tarball URL still makes npm fetch that URL
  # even though the lock points the package at a store path, and npmConfigHook
  # runs offline. Rewrite those specs to the resolved version so npm uses the
  # lock entry.
  workspaceUrlDeps = ''
    node ${./paseo-workspace-url-deps.mjs}
  '';

  # Gorhom's public entry point omits the internal provider and layout constant
  # used by SheetHostScope, so the app renders an undefined component and fails
  # with React error #130. Both the daemon's bundled web UI and the desktop app
  # are built from packages/app, and each derivation has its own `src`, so
  # each takes the patch.
  appPatches = [ ./patches/paseo-bottom-sheet-internal-imports.patch ];

  # Upstream can force Paseo tool injection off at launch (`--no-inject-mcp`)
  # but not on: `daemon.mcp.injectIntoAgents` is otherwise a config.json
  # setting that defaults to false and that the app can toggle at runtime. The
  # patch adds the matching `--inject-mcp`. A launch flag marks the setting as
  # override-controlled, so the daemon rejects runtime changes to it. Only the
  # daemon reads it, so the desktop derivation does not take this patch.
  daemonPatches = [ ./patches/paseo-inject-mcp-flag.patch ];

  # main.ts calls setDesktopName("Paseo.desktop"), which replaces the
  # CHROME_DESKTOP the Nix wrapper sets. Electron derives the Wayland app_id
  # from it, so the window would match the hidden `Paseo` entry, and GNOME would
  # show it apart from a pinned `paseo-desktop` launcher. The patch keeps the
  # wrapper's value when one is set. Only the desktop app runs main.ts.
  desktopPatches = [ ./patches/paseo-desktop-name-from-env.patch ];

  # The lock without the optional platform binaries for other hosts, which
  # importNpmLock would otherwise fetch and carry in `npmDeps`. See that file
  # for the rule and why it needs no maintenance.
  npmLock = config.unstablePkgs.callPackage ./paseo-npm-lock.nix { };

  paseo =
    (config.unstablePkgs.callPackage "${sources.paseo}/nix/package.nix" {
      buildNpmPackage =
        args:
        config.unstablePkgs.buildNpmPackage (
          args
          // {
            patches = (args.patches or [ ]) ++ appPatches ++ daemonPatches;
            npmDeps = config.unstablePkgs.importNpmLock {
              npmRoot = args.src;
              package = npmPackage args.src;
              packageLock = npmLock args.src;
            };
            inherit (config.unstablePkgs.importNpmLock) npmConfigHook;
            postPatch = (args.postPatch or "") + workspaceUrlDeps;
          }
        );
    }).overrideAttrs
      (old: {
        postInstall = (old.postInstall or "") + ''
          while IFS= read -r src; do
            rel="''${src#./}"
            dest="$out/lib/paseo/$(dirname "$rel")/node-pty"
            mkdir -p "$dest"
            cp -a "$src/." "$dest/"
          done < <(find . -type d -path "*/node_modules/node-pty")
        '';
      });

  # The desktop app is a second upstream derivation (`nix/desktop-package.nix`)
  # that inherits the daemon's `npmDeps`, so the dependency fetch is paid once.
  # Two things differ from a plain `callPackage` of it:
  #
  # 1. It needs importNpmLock's `npmConfigHook` by hand. Its `npmDeps` comes
  #    from the daemon (see above), but nixpkgs' default hook is the
  #    fetchNpmDeps one, which does not understand a lockfile of store paths.
  # 2. `buildVersion` is metadata only (the version Electron reports).
  #    Upstream's flake derives it from `revCount`, which a npins pin does not
  #    have, so pass the plain package version.
  desktopPackage = config.unstablePkgs.callPackage "${sources.paseo}/nix/desktop-package.nix" {
    inherit paseo;
    buildVersion = paseo.version;
    buildNpmPackage =
      args:
      config.unstablePkgs.buildNpmPackage (
        args
        // {
          npmConfigHook = config.unstablePkgs.importNpmLock.npmConfigHook;
          patches = (args.patches or [ ]) ++ appPatches ++ desktopPatches;
          postPatch = (args.postPatch or "") + workspaceUrlDeps;
        }
      );
  };

  jsonFormat = pkgs.formats.json { };

  settingsFile = jsonFormat.generate "paseo-config.json" cfg.settings;

  # `%h`/`%u` are systemd specifiers resolved by the user manager. A user unit
  # does not inherit a login PATH, and the agents the daemon spawns need the
  # user's CLIs, so set it explicitly. The trailing /usr dirs are the distro's
  # on non-NixOS hosts such as Ubuntu, and are harmless on NixOS.
  servicePath = lib.concatStringsSep ":" [
    "%h/.nix-profile/bin"
    "%h/.local/state/nix/profile/bin"
    "/etc/profiles/per-user/%u/bin"
    "/run/current-system/sw/bin"
    "/run/wrappers/bin"
    "/nix/var/nix/profiles/default/bin"
    "/usr/local/bin"
    "/usr/bin"
    "/bin"
  ];

  # Wrapper for the daemon's background `git fetch`, used when gitIdentityFile
  # is set. A wrapper rather than an inline `GIT_SSH_COMMAND=ssh -i …` because
  # systemd's `Environment=` splits on whitespace, and IdentityAgent=none
  # because the point of a dedicated key is that no agent is consulted at all:
  # on a host with no graphical session the only agent in reach cannot reach
  # its passphrase and fails through a GUI prompter with no display to open.
  # BatchMode=yes turns any future credential problem into a fast, visible
  # error instead of a fetch hanging on a prompt nobody can answer.
  gitSshCommand = pkgs.writeShellScript "paseo-git-ssh" ''
    exec ${pkgs.openssh}/bin/ssh \
      -i ${lib.escapeShellArg cfg.gitIdentityFile} \
      -o IdentitiesOnly=yes \
      -o IdentityAgent=none \
      -o BatchMode=yes \
      "$@"
  '';

  environment = {
    PASEO_HOME = cfg.dataDir;
    PASEO_LISTEN = "${cfg.listenAddress}:${toString cfg.port}";
    PATH = servicePath;
  }
  // lib.optionalAttrs (cfg.hostnames != [ ]) {
    PASEO_HOSTNAMES = lib.concatStringsSep "," cfg.hostnames;
  }
  // lib.optionalAttrs cfg.webUi.enable {
    PASEO_WEB_UI_ENABLED = "true";
  }
  // lib.optionalAttrs (cfg.gitIdentityFile != null) {
    GIT_SSH_COMMAND = "${gitSshCommand}";
  }
  // lib.optionalAttrs cfg.forwardSshAgent {
    # `%t` is the user manager's runtime dir. The same specifier and socket
    # path home-manager's services.ssh-agent unit passes to `ssh-agent -a`, so
    # the two cannot drift apart.
    SSH_AUTH_SOCK = "%t/${config.services.ssh-agent.socket}";
  }
  // cfg.environment;
in
{
  options.paseo = {
    # Off by default so a consuming deployment opts in, matching `pi`.
    # This repo's profiles build standalone, so a consumer that enables it is
    # the only place it really runs; `profiles/coverage.nix` exercises it.
    enable = lib.mkEnableOption "the Paseo daemon";

    package = lib.mkOption {
      type = lib.types.package;
      default = paseo;
      defaultText = lib.literalExpression "patched paseo built from the npins pin";
      description = "Paseo package to run.";
    };

    # Kept independent of `enable` on purpose: the desktop app bundles and
    # manages its own daemon, and attaches to an already-running one instead of
    # starting a second, so a workstation that runs the app does not need this
    # module's user service as well.
    desktop = {
      enable = lib.mkEnableOption "the Paseo desktop app (Electron)";

      package = lib.mkOption {
        type = lib.types.package;
        default = desktopPackage;
        defaultText = lib.literalExpression "paseo-desktop built from the npins pin";
        description = "Paseo desktop package to install.";
      };
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 6767;
      description = "Port the daemon listens on.";
    };

    # Paseo is a user service here, not the upstream system service, so its
    # firewall rule is not ours to make. `0.0.0.0` keeps loopback working for
    # the CLI and Paseo's SSH transport and avoids waiting on tailscale0 coming
    # up, but then the tailnet-scoped rule in the consuming NixOS config is the
    # only thing keeping the port off the LAN. The assertion below is the
    # in-repo half of that guard.
    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      example = "0.0.0.0";
      description = ''
        Address for the daemon to bind to. Defaults to loopback; `0.0.0.0` is
        common for tailnet-only deployments, where the firewall does the
        scoping.
      '';
    };

    hostnames = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "nixos-server.tailnet.example" ];
      description = ''
        Hostnames the daemon accepts in the Host header (DNS-rebinding
        protection). Localhost and IP addresses are always accepted; this only
        adds names, for clients reaching it by MagicDNS rather than by IP.
      '';
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/.paseo";
      description = "Directory for daemon state (PASEO_HOME).";
    };

    # The daemon hashes PASEO_PASSWORD in memory at startup and never persists
    # it. An EnvironmentFile keeps the plaintext out of the world-readable
    # store, so this is a path the consuming deployment provides — this repo
    # owns no secrets of its own.
    #
    # Deliberately `str` and not `path`: a path *literal* here (`./paseo.env`)
    # would be copied into the world-readable Nix store, leaking the password.
    # Consumers without agenix (e.g. the Ubuntu desktop) must pass an absolute
    # path string to a file they manage themselves.
    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/run/agenix/paseo/env";
      description = ''
        Absolute path to a systemd EnvironmentFile supplying `PASEO_PASSWORD`.
        Must be a string, not a path literal — see the comment above.
      '';
    };

    # The daemon fetches in the background, with nobody present, so it must not
    # depend on an SSH agent: on a host without a graphical session the only
    # agent in reach (GNOME's gcr-ssh-agent) cannot reach its key passphrases
    # and prompts through a GUI dialog that has no display, failing the fetch.
    # Point this at a passphrase-free key dedicated to the repos the daemon
    # fetches — a read-only deploy key, say — and the module points
    # `GIT_SSH_COMMAND` at exactly that key, with no agent involved.
    #
    # Deliberately `str` and not `path`, for the same reason as
    # environmentFile: a path literal here would be copied into the
    # world-readable Nix store.
    gitIdentityFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/run/agenix/server/paseo-repo-key";
      description = ''
        Absolute path to a passphrase-free private key used by the daemon's
        background `git fetch`. Must be a string, not a path literal — see the
        comment above. Left unset, the fetch inherits whatever agent the
        environment provides, which only works where a person is present to
        answer for the key.
      '';
    };

    # A user unit does not inherit the login shell's SSH_AUTH_SOCK (that comes
    # from sshAuthSock.initialization in ssh.nix, which only shells source), so
    # without this the agents the daemon spawns have no way to reach an agent.
    #
    # Off by default because it is a delegation of authority: every agent, and
    # anything prompt-injected into one, can then sign with every key loaded
    # in that agent, as you. It is not a substitute for gitIdentityFile — the
    # agent is only as full as your last unlock, so after a reboot it is empty
    # and an unattended job has nothing to sign with.
    #
    # Note that when gitIdentityFile is also set, its `GIT_SSH_COMMAND` is
    # inherited by the agents too, so their `git` over SSH uses that key with
    # no agent; plain `ssh` and anything else still uses this socket.
    forwardSshAgent = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether to set `SSH_AUTH_SOCK` in the daemon's environment, pointing at
        the home-manager `services.ssh-agent` socket, so the agents it spawns
        can authenticate with keys held in that agent. To use a different
        agent, set `SSH_AUTH_SOCK` in `environment` instead.
      '';
    };

    relay.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether to register with the hosted app.paseo.sh relay. Off by
        default: tailnet-only.
      '';
    };

    # Off by default: without it the daemon only answers Paseo clients and `/`
    # is a 404. The UI is served from the daemon's own port, so it inherits the
    # listen address and password gate.
    webUi.enable = lib.mkEnableOption "the web UI bundled with the daemon";

    environment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "Extra environment variables for the daemon.";
    };

    settings = lib.mkOption {
      inherit (jsonFormat) type;
      default = { };
      description = ''
        Rendered to JSON and installed as `$PASEO_HOME/config.json` on every
        start, mirroring upstream's module, so settings changed from the CLI
        or app last only until the next restart. The module always sets
        `agents.resumeOnStartup = true`.
      '';
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.desktop.enable {
      home.packages = [ cfg.desktop.package ];
    })

    (lib.mkIf cfg.enable {
      # Refusing to build beats printing a warning nobody reads: an
      # unauthenticated daemon on loopback is a reasonable local convenience, but
      # the moment it is reachable from elsewhere the password stops being
      # optional.
      assertions = [
        {
          assertion = !cfg.forwardSshAgent || config.services.ssh-agent.enable;
          message = ''
            paseo.forwardSshAgent is set but services.ssh-agent is not enabled,
            so there is no socket to point SSH_AUTH_SOCK at. Enable
            `services.ssh-agent`, or set SSH_AUTH_SOCK in `paseo.environment`
            to an agent you run yourself.
          '';
        }
        {
          assertion = cfg.listenAddress == "127.0.0.1" || cfg.environmentFile != null;
          message = ''
            paseo.listenAddress is "${cfg.listenAddress}" but no environmentFile
            is set, so the daemon would accept unauthenticated requests from the
            network — and it can run shell commands as you. Set
            `paseo.environmentFile` to a file defining PASEO_PASSWORD, and make
            sure the port is reachable only where you intend (a tailnet-scoped
            firewall rule on NixOS, `tailscale serve` elsewhere).
          '';
        }
      ];

      home.packages = [ cfg.package ];

      # Every deployment gets this, with no option: the unit restarts whenever a
      # switch changes it, and on failure, and either would otherwise silently
      # stop the agents that were mid-task. With it, those agents reopen and
      # are sent Paseo's resume prompt. The app's own toggle for it cannot
      # stick, because each start reinstalls config.json from `settings`.
      paseo.settings.agents.resumeOnStartup = true;

      systemd.user.services.paseo = {
        Unit = {
          Description = "Paseo - self-hosted daemon for AI coding agents";
          After = [ "network.target" ];
        };

        Service = {
          Type = "simple";
          # `--inject-mcp` is unconditional, with no option to turn it off:
          # every deployment of these dotfiles gives the agents Paseo launches
          # its orchestration tools (create agents and workspaces, schedules,
          # terminals), and the app cannot switch them off at runtime. This
          # needs the patched build; see `daemonPatches`.
          ExecStart =
            "${cfg.package}/bin/paseo-server --inject-mcp"
            + lib.optionalString (!cfg.relay.enable) " --no-relay";
          Environment = lib.mapAttrsToList (k: v: "${k}=${v}") environment;
          EnvironmentFile = lib.optional (cfg.environmentFile != null) cfg.environmentFile;

          # home-manager has no `systemd.user.tmpfiles`, so create the state dir
          # here; install the rendered config too, as upstream's module does.
          # Absolute paths: the unit's PATH has no coreutils on non-NixOS hosts.
          ExecStartPre = pkgs.writeShellScript "paseo-prepare" ''
            ${pkgs.coreutils}/bin/mkdir -p ${lib.escapeShellArg cfg.dataDir}
            ${pkgs.coreutils}/bin/install -m 0600 ${settingsFile} ${lib.escapeShellArg cfg.dataDir}/config.json
          '';

          Restart = "on-failure";
          RestartSec = 5;
          KillSignal = "SIGTERM";
          TimeoutStopSec = 15;
        };

        Install.WantedBy = [ "default.target" ];
      };
    })
  ];
}
