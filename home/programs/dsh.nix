{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.dsh;

  dshPackage = config.unstablePkgs.deepseek-harness;

  # DSH's default harness home. `DSH_HOME` can move it at launch, but the module
  # only manages the default: nothing here asks a deployment to move it.
  configDir = "${config.home.homeDirectory}/.dsh";

  jsonFormat = pkgs.formats.json { };

  # The home patch applies to every profile and wins over the profile patch the
  # web Models page writes. Its two rows are independent on purpose: the model
  # row leaves provider configuration to the UI, and only a declared
  # `providers` takes that away.
  patch =
    lib.optional (cfg.providers != { }) {
      id = "llm-pi-ai";
      config.providers = cfg.providers;
    }
    ++ lib.optional (cfg.provider != null) {
      id = "agent-default-model";
      config = {
        inherit (cfg) provider model;
      };
    };

  # `pkgs.formats.yaml` is a function in this nixpkgs, hence the `{ }`; it
  # renders YAML 1.1 through remarshal, rather than `lib.generators.toYAML`,
  # which is `toJSON` and would write a JSON document with a `.yml` name.
  patchFile = (pkgs.formats.yaml { }).generate "dsh-cordis.patch.yml" patch;

  # DSH resolves a credential reference from the environment it was launched
  # in, so every value has to be exported before `dsh` starts: a variable set
  # later reaches neither resolution nor DSH's credential description. Its
  # other sources are the store the web UI writes and `.env` files under its
  # home; a generated `.env` would be world-readable in the Nix store, and the
  # store is the UI's to own.
  #
  # Wrapping the binary keeps each value out of the store and out of every
  # other process: it is read from the file at launch and only the `dsh`
  # process (and what it spawns) inherits it. The package itself is not
  # installed alongside, so the two `dsh` entries cannot race on `PATH`.
  credentialExports = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (name: file: ''
      if [[ ! -r ${lib.escapeShellArg file} ]]; then
        echo ${lib.escapeShellArg "dsh: cannot read ${file}; ${name} is not deployed"} >&2
        exit 1
      fi
      ${name}="$(tr -d '\n' < ${lib.escapeShellArg file})"
      export ${name}
    '') cfg.authFiles
  );

  wrapped = pkgs.writeShellApplication {
    name = "dsh";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      ${credentialExports}
      exec ${lib.getExe dshPackage} "$@"
    '';
  };

  # Attribute names become shell variable names in `credentialExports`.
  badAuthNames = lib.filter (name: builtins.match "[A-Za-z_][A-Za-z0-9_]*" name == null) (
    lib.attrNames cfg.authFiles
  );
in
{
  options.dsh = {
    # Off by default so a consuming deployment opts in, matching `pi.enable`
    # and `claude.enable`.
    enable = lib.mkEnableOption "the DeepSeek Harness";

    providers = lib.mkOption {
      type = lib.types.attrsOf jsonFormat.type;
      default = { };
      example = lib.literalExpression ''
        {
          opencode-go.apiKeyEnv = "OPENCODE_API_KEY";
        }
      '';
      description = ''
        pi-ai provider routes to declare in the generated home patch, keyed by
        route id. Each value is one provider profile in DSH's own format —
        `apiKeyEnv`, `displayName`, `api`, `baseURL`, `models`,
        `modelOverrides`, … — and is written verbatim. An empty profile
        (`opencode-go = { }`) defers to pi-ai's own ambient environment
        discovery for the credential.

        Empty, the default, writes no `llm-pi-ai` row at all: every provider is
        configured through the web **Settings → Models** page. Declaring any
        route here takes that page's provider editing away, because the home
        patch wins over the profile patch the page writes and a form save it
        would override is refused. Set the option to `{ }` again to hand the
        page back.

        This writes to the Nix store, so never put a key in a value; use
        {option}`authFiles` or the Models page.
      '';
    };

    provider = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "opencode-go";
      description = ''
        Route that {option}`model` names, written with it to the
        `agent-default-model` row. Set both or neither.

        This row does not touch {option}`providers`, so a route configured in
        the web UI — or one of DSH's built-in routes, such as
        `deepseek-official` — can be made the default too.
      '';
    };

    model = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "deepseek-v4.1-flash";
      description = ''
        Model new sessions start on, as a bare id on the route named by
        {option}`provider`. Null leaves whatever default is saved in DSH's
        settings in place.
      '';
    };

    authFiles = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        OPENCODE_API_KEY = "/run/agenix/opencode-go";
      };
      description = ''
        Credentials for the `dsh` process, keyed by environment-variable name
        and valued by an absolute path to a file holding the value. The wrapped
        command checks each file, reads it, and exports it before `dsh` starts,
        so the value never enters the Nix store and only `dsh` and what it
        spawns inherit it.

        Values must be strings, not path literals: a path would be copied to the
        world-readable store. An unreadable file stops `dsh` with the variable
        named, rather than starting with the credential missing. Names must be
        valid environment-variable names, since they are exported as shell
        variables.

        Empty, the default, installs the plain package. Credentials then come
        from DSH's own store — the web **Settings → Models** page writes
        {file}`$DSH_HOME/.credentials.yaml` — which takes precedence over an
        exported value when both exist.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = (cfg.provider == null) == (cfg.model == null);
        message = ''
          dsh.provider and dsh.model name the default session model together:
          set both, or neither. Currently provider = ${
            if cfg.provider == null then "null" else ''"${cfg.provider}"''
          }, model = ${if cfg.model == null then "null" else ''"${cfg.model}"''}.
        '';
      }
      {
        assertion = badAuthNames == [ ];
        message = ''
          dsh.authFiles has keys that are not environment variable names:
          ${lib.concatStringsSep ", " badAuthNames}.
          Use letters, digits and `_`, not starting with a digit.
        '';
      }
    ];

    home.packages = [ (if cfg.authFiles == { } then dshPackage else wrapped) ];

    home.file = lib.optionalAttrs (patch != [ ]) {
      "${configDir}/cordis.patch.yml" = {
        # DSH writes its profile patch (`profiles/<name>/cordis.patch.yml`) and
        # its credential store, not this file, so replacing a leftover real one
        # loses nothing the harness owns.
        force = true;
        source = patchFile;
      };
    };
  };
}
