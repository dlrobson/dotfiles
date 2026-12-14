{
  config,
  options,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.pi;
  piPackage = config.programs.pi-coding-agent.package;

  # A disabled job leaves no unit behind, so a deployment can declare a job
  # once and turn it off per host.
  enabledJobs = lib.filterAttrs (_: job: job.enable) cfg.jobs;

  # Job names become systemd unit names (`pi-job-<name>`), so keep them to the
  # characters a unit name cannot misread.
  badJobNames = lib.filter (name: builtins.match "[A-Za-z0-9_-]+" name == null) (
    lib.attrNames cfg.jobs
  );

  # The window trigger job is left out: its own assertion names the option to
  # set, and its model never falls back to `pi.model`.
  modellessJobs = lib.attrNames (
    lib.filterAttrs (
      name: job: job.model == null && !(cfg.windowTrigger.enable && name == "window-trigger")
    ) enabledJobs
  );

  # A definition counts unless every branch of it is a false `mkIf`, so a
  # consumer's `mkIf` that is off on this host does not trip the assertion.
  isLiveDefinition =
    value:
    if value._type or "" == "merge" then
      lib.any isLiveDefinition value.contents
    else if value._type or "" == "if" then
      value.condition && isLiveDefinition value.content
    else if value._type or "" == "override" then
      isLiveDefinition value.content
    else
      true;

  # Every module definition of `pi.jobs.window-trigger`, this module's
  # included. `attrsOf` merges definitions of one name silently, so more than
  # one while the trigger is enabled means a consumer's job is mixed into it.
  windowTriggerDefinitions = lib.filter (
    def:
    lib.isAttrs def.value && def.value ? window-trigger && isLiveDefinition def.value.window-trigger
  ) options.pi.jobs.definitionsWithLocations;

  # Where `notify` jobs keep their latest answer, their sessions by default,
  # and the `unread` and `failed` markers that `pi-job` and the shell notice
  # read.
  jobsStateRoot = "${config.xdg.stateHome}/pi-jobs";
  jobStateDir = name: "${jobsStateRoot}/${name}";
  notifyJobs = lib.filterAttrs (_: job: job.notify) enabledJobs;

  # Shared by every scheduled run: one-shot, and none of the resources that
  # only matter interactively. Tools, MCP, skills, context files and whether
  # the session is kept are per job. Extensions stay loaded because a provider
  # package in `pi.packages` can decide how a request is authenticated and
  # billed.
  jobArgs =
    job:
    [
      "--print"
    ]
    ++ (
      if job.sessionDir == null then
        [ "--no-session" ]
      else
        [
          "--session-dir"
          job.sessionDir
        ]
    )
    ++ [
      "--thinking"
      job.thinking
    ]
    ++ (
      if job.tools == [ ] then
        [ "--no-tools" ]
      else
        [
          "--tools"
          (lib.concatStringsSep "," job.tools)
        ]
    )
    ++ lib.optionals (!job.mcp) [ "--no-mcp" ]
    ++ lib.optionals (!job.skills) [ "--no-skills" ]
    ++ lib.optionals (!job.contextFiles) [ "--no-context-files" ]
    ++ [
      "--no-prompt-templates"
      "--no-themes"
    ]
    ++ lib.optionals (job.model != null) [
      "--model"
      job.model
    ]
    ++ job.extraArgs;

  # A run works in a fresh directory, `$PI_JOB_DIR`, deleted when it ends:
  # `preRun` writes there, relative attachments are read from there, and the
  # answer lands there before `output` or `postRun` see it. `set -e` stops the
  # run at the first failing step, so Pi never prompts on a partial `preRun`
  # and `postRun` never handles a failed answer.
  #
  # `output` is written through a temporary file beside it, so a failed run
  # leaves the previous answer rather than half of a new one.
  mkJobScript =
    name: job:
    let
      prompt =
        if lib.isPath job.prompt then
          # Read at build time, not run time: a source path from the consuming
          # repo is not in the store, so a unit that pointed at it would break
          # as soon as that checkout moved or disappeared.
          lib.escapeShellArg (builtins.readFile job.prompt)
        else
          lib.escapeShellArg job.prompt;

      # A path literal is copied to the store. An absolute string is used as
      # is. A relative string names a file `preRun` wrote into `$PI_JOB_DIR`.
      attachment =
        file:
        if lib.isPath file || lib.hasPrefix "/" file then
          lib.escapeShellArg "@${file}"
        else
          ''@"$PI_JOB_DIR"/${lib.escapeShellArg file}'';

      step =
        stepName: text:
        pkgs.writeShellScript "pi-job-${name}-${stepName}" ''
          set -euo pipefail
          ${text}
        '';
    in
    pkgs.writeShellScript "pi-job-${name}" ''
      set -euo pipefail
      ${lib.optionalString (job.path != [ ]) ''
        export PATH=${lib.escapeShellArg (lib.makeBinPath job.path)}:"$PATH"
      ''}
      PI_JOB_DIR=$(${pkgs.coreutils}/bin/mktemp -d -t pi-job-${name}.XXXXXX)
      export PI_JOB_DIR
      trap '${pkgs.coreutils}/bin/rm -rf "$PI_JOB_DIR"' EXIT

      ${lib.optionalString (job.preRun != "") ''
        (cd "$PI_JOB_DIR" && ${step "pre-run" job.preRun})
        if [ -e "$PI_JOB_DIR/skip" ]; then
          echo "Skipped: $(${pkgs.coreutils}/bin/cat "$PI_JOB_DIR/skip")"
          exit 0
        fi
      ''}
      ${lib.optionalString (job.sessionDir != null) ''
        ${pkgs.coreutils}/bin/mkdir -p ${lib.escapeShellArg job.sessionDir}
      ''}
      ${piPackage}/bin/pi ${lib.escapeShellArgs (jobArgs job)} -- ${
        lib.concatMapStringsSep " " attachment job.attachments
      } ${prompt} > "$PI_JOB_DIR/answer"

      ${
        if job.output != null then
          ''
            PI_JOB_ANSWER=${lib.escapeShellArg job.output}
            ${pkgs.coreutils}/bin/mkdir -p "$(${pkgs.coreutils}/bin/dirname "$PI_JOB_ANSWER")"
            tmp="$PI_JOB_ANSWER.tmp.$$"
            trap '${pkgs.coreutils}/bin/rm -rf "$PI_JOB_DIR" "$tmp"' EXIT
            ${pkgs.coreutils}/bin/cp "$PI_JOB_DIR/answer" "$tmp"
            ${pkgs.coreutils}/bin/mv -f "$tmp" "$PI_JOB_ANSWER"
          ''
        else
          ''
            PI_JOB_ANSWER="$PI_JOB_DIR/answer"
            ${pkgs.coreutils}/bin/cat "$PI_JOB_ANSWER"
          ''
      }
      export PI_JOB_ANSWER
      ${lib.optionalString (job.postRun != "") ''
        (cd "$PI_JOB_DIR" && ${step "post-run" job.postRun})
      ''}
      ${lib.optionalString job.notify ''
        state=${lib.escapeShellArg (jobStateDir name)}
        ${pkgs.coreutils}/bin/mkdir -p "$state"
        ${pkgs.coreutils}/bin/cp "$PI_JOB_ANSWER" "$state/answer.md.tmp"
        ${pkgs.coreutils}/bin/mv -f "$state/answer.md.tmp" "$state/answer.md"
        ${pkgs.coreutils}/bin/rm -f "$state/failed"
        ${pkgs.coreutils}/bin/date -Is > "$state/unread"
      ''}
    '';

  # Written by `OnFailure=` rather than by the job script, so a run killed by
  # a signal or a timeout is still reported.
  markFailed = pkgs.writeShellScript "pi-job-failed" ''
    set -eu
    state=${lib.escapeShellArg jobsStateRoot}/"$1"
    ${pkgs.coreutils}/bin/mkdir -p "$state"
    ${pkgs.coreutils}/bin/date -Is > "$state/failed"
  '';

  # Bash arrays describing the jobs, read by ./pi-job.bash.
  bashArray = values: "(" + lib.concatMapStringsSep " " lib.escapeShellArg values + ")";
  bashMap =
    attrs:
    "("
    + lib.concatStringsSep " " (
      lib.mapAttrsToList (name: value: "[${lib.escapeShellArg name}]=${lib.escapeShellArg value}") attrs
    )
    + ")";

  # glamour's dark style with `- ` bullets, the list marker Slack keeps when an
  # answer is pasted into it. glamour v2 (glow 3) lives under charm.land/glamour/v2,
  # v1 (glow 2) under github.com/charmbracelet/glamour.
  glowStyle = pkgs.runCommand "pi-job-glow-style.json" { nativeBuildInputs = [ pkgs.jq ]; } ''
    style=${pkgs.glow.goModules}/charm.land/glamour/v2/styles/dark.json
    [ -e "$style" ] || style=${pkgs.glow.goModules}/github.com/charmbracelet/glamour/styles/dark.json
    jq '.item.block_prefix = "- "' "$style" > $out
  '';

  piJob = pkgs.writeShellApplication {
    name = "pi-job";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.glow
      pkgs.gnused
      pkgs.jq
    ];
    text = ''
      pi=${piPackage}/bin/pi
      state_root=${lib.escapeShellArg jobsStateRoot}
      glow_style=${glowStyle}
      jobs=${bashArray (lib.attrNames enabledJobs)}
      declare -A notify=${bashMap (lib.mapAttrs (_: _: "1") notifyJobs)}
      declare -A sessions=${
        bashMap (
          lib.mapAttrs (_: job: job.sessionDir) (lib.filterAttrs (_: job: job.sessionDir != null) enabledJobs)
        )
      }

      ${builtins.readFile ./pi-job.bash}
    '';
  };

  jobCompletions =
    let
      names = jobs: lib.escapeShellArg (lib.concatStringsSep " " (lib.attrNames jobs));
      sessionJobs = lib.filterAttrs (_: job: job.sessionDir != null) enabledJobs;
      answerJobs = lib.filterAttrs (_: job: job.notify || job.sessionDir != null) enabledJobs;
      words = n: "test (count (commandline -opc)) -eq ${toString n}";
    in
    ''
      complete -c pi-job -f
      complete -c pi-job -n __fish_use_subcommand -a list -d 'List jobs and their state'
      complete -c pi-job -n __fish_use_subcommand -a history -d 'List the runs of a job'
      complete -c pi-job -n __fish_use_subcommand -a open -d 'Open the session of a run in Pi'
      complete -c pi-job -n __fish_use_subcommand -a show -d 'Print the answer of a run'
      complete -c pi-job -n __fish_use_subcommand -a run -d 'Start the job now'
      complete -c pi-job -n __fish_use_subcommand -a log -d 'Show the job journal'
      complete -c pi-job -n '__fish_seen_subcommand_from history open; and ${words 2}' -a ${names sessionJobs}
      complete -c pi-job -n '__fish_seen_subcommand_from show; and ${words 2}' -a ${names answerJobs}
      complete -c pi-job -n '__fish_seen_subcommand_from run log; and ${words 2}' -a ${names enabledJobs}
      # The run number, described by when it started.
      complete -c pi-job -n '__fish_seen_subcommand_from open show; and ${words 3}' -k -a '(pi-job __complete-runs (commandline -opc)[3])'
    '';

  # Builtins only, no subprocess, so every new shell stays fast.
  jobNotice = ''
    begin
        set -l ready
        set -l failed
        for name in ${lib.escapeShellArgs (lib.attrNames notifyJobs)}
            test -e ${lib.escapeShellArg jobsStateRoot}/$name/unread; and set -a ready $name
            test -e ${lib.escapeShellArg jobsStateRoot}/$name/failed; and set -a failed $name
        end
        if set -q ready[1]
            echo "Pi jobs ready: "(string join ', ' $ready)". Run 'pi-job open <name>'."
        end
        if set -q failed[1]
            echo "Pi jobs failed: "(string join ', ' $failed)". Run 'pi-job log <name>'."
        end
    end
  '';
in
{
  options.pi = {
    # A provider's usage window starts at the first request after the last
    # one expired. A one-word prompt on a schedule opens it before work begins.
    # Enabling it defines the `window-trigger` entry of `pi.jobs`, so the unit
    # is `pi-job-window-trigger`. The name is reserved while it is enabled.
    windowTrigger = {
      enable = lib.mkEnableOption "scheduled one-word Pi prompts that open a provider's usage window";

      schedule = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "*-*-* 06:00:00 America/New_York" ];
        description = "`OnCalendar` entries for the window trigger timer.";
      };

      # No default, like `pi.provider`: which subscription has a window to
      # open is a per-deployment choice.
      model = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "anthropic/claude-haiku-5-5";
        description = ''
          Model the trigger prompts, as `provider/id`, passed to `pi --model`.
          Use the cheapest model on the provider whose window should open.
        '';
      };
    };

    # Any number of prompts on their own schedules. The only job this module
    # defines is `window-trigger`, from `pi.windowTrigger`. Every other job is a
    # deployment's choice, because what is worth reading on a schedule is not
    # this repo's to decide.
    jobs = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, config, ... }:
          {
            options = {
              enable = lib.mkEnableOption "this scheduled Pi job";

              notify = lib.mkOption {
                type = lib.types.bool;
                default = false;
                description = ''
                  Whether to keep the job's results for `pi-job` and announce
                  them in new fish shells. Each successful run saves its answer
                  to {file}`$XDG_STATE_HOME/pi-jobs/<name>/answer.md` and marks
                  it unread, and a failed run is marked failed. New interactive
                  fish shells list the unread and failed jobs until
                  `pi-job open`, `pi-job show` or `pi-job log` clears them.

                  Also keeps the session by default, under
                  {file}`$XDG_STATE_HOME/pi-jobs/<name>/sessions`, so
                  `pi-job open <name>` can carry on from the answer. It reopens
                  the session with every tool enabled, not the job's
                  {option}`tools`, because the run is over and a person is now
                  asking the questions.
                '';
              };

              schedule = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                example = [ "*-*-* 07:00:00 America/New_York" ];
                description = ''
                  `OnCalendar` entries for the job's timer, in systemd's calendar
                  syntax. An empty list creates the service without a timer, so
                  `systemctl --user start pi-job-<name>` still runs it on demand.
                '';
              };

              prompt = lib.mkOption {
                type = lib.types.either lib.types.lines lib.types.path;
                example = "Summarise today's top five stories in one paragraph each.";
                description = ''
                  Prompt passed to `pi --print`, as inline text or a path to a
                  file. The file is read when the configuration is built, so the
                  prompt is part of the unit rather than a path the service has
                  to find at run time.

                  The job runs unattended, so the prompt is the whole
                  instruction. There is no conversation to correct it.
                '';
              };

              model = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = cfg.model;
                defaultText = lib.literalExpression "config.pi.model";
                example = "opencode-go/deepseek-v4.1-flash";
                description = ''
                  Model the job prompts, as `provider/id`, passed to `pi --model`.
                  Defaults to {option}`pi.model`, so a deployment sets this only
                  for a job that should use a different one.
                '';
              };

              thinking = lib.mkOption {
                type = lib.types.enum [
                  "off"
                  "minimal"
                  "low"
                  "medium"
                  "high"
                  "xhigh"
                  "max"
                ];
                default = "off";
                description = ''
                  Reasoning level, passed to `pi --thinking`. Off by default
                  because nobody is watching the run: raise it for a job whose
                  answer needs reasoning rather than retrieval.
                '';
              };

              tools = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                example = [
                  "web_search"
                  "fetch_content"
                ];
                description = ''
                  Tools the job may call, passed to `pi --tools` as a
                  comma-separated allowlist. Empty disables every tool with
                  `--no-tools`, the default: a scheduled run reads and writes
                  nothing unless the job names what it needs.

                  Extension tools count, so `pi-web-access`'s `web_search`,
                  `source_check`, `fetch_content` and `get_search_content` are
                  available to a job that lists them.

                  MCP tools are filtered only once an entry starts with `mcp__`.
                  A list with no such entry leaves every MCP tool enabled when
                  {option}`mcp` is on, so name them, e.g.
                  `mcp__slack__slack_search_public`.
                '';
              };

              mcp = lib.mkOption {
                type = lib.types.bool;
                default = false;
                description = ''
                  Whether the job connects the servers in {option}`pi.mcpServers`.
                  Off by default, because starting those servers is startup work
                  a scheduled run rarely needs.
                '';
              };

              skills = lib.mkOption {
                type = lib.types.bool;
                default = false;
                description = ''
                  Whether the job loads installed skills. Off by default, because
                  a prompt that depends on a skill is better written to say so.
                '';
              };

              contextFiles = lib.mkOption {
                type = lib.types.bool;
                default = false;
                description = ''
                  Whether Pi discovers `AGENTS.md` and `CLAUDE.md` from the
                  working directory. Off by default, so a job's behaviour comes
                  from its prompt rather than from whichever repository it runs
                  in.
                '';
              };

              workingDirectory = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                example = "/home/daniel/src/notes";
                description = ''
                  Directory the job runs in, as the unit's `WorkingDirectory`.
                  Null leaves systemd's default, the user's home directory. Pi
                  resolves project configuration and relative paths from it.
                '';
              };

              output = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = null;
                example = "/home/daniel/notes/news.md";
                description = ''
                  File the final answer is written to, replacing what was there.
                  Its parent directory is created if missing, and the write goes
                  through a temporary file, so a failed run leaves the previous
                  answer intact.

                  Null sends the answer to the journal instead, readable with
                  `journalctl --user -u pi-job-<name>`. It must be a string, not
                  a Nix path literal: a path literal names a read-only store
                  location.
                '';
              };

              attachments = lib.mkOption {
                type = lib.types.listOf (lib.types.either lib.types.path lib.types.str);
                default = [ ];
                example = lib.literalExpression ''
                  [
                    ./weekly/format.md
                    "activity.json"
                  ]
                '';
                description = ''
                  Files whose contents are added to the prompt, passed to Pi as
                  `@file` ahead of it. A job given its input this way needs no
                  `read` tool to see it.

                  A path literal is copied to the store when the configuration
                  is built. An absolute string is read at run time. A relative
                  string names a file in `$PI_JOB_DIR`, the run's own directory,
                  which is how a file written by {option}`preRun` reaches the
                  prompt.
                '';
              };

              path = lib.mkOption {
                type = lib.types.listOf (lib.types.either lib.types.package lib.types.str);
                default = [ ];
                example = lib.literalExpression "[ pkgs.jq pkgs.glab ]";
                description = ''
                  Packages whose {file}`bin` directories go at the front of
                  `PATH` for the whole run: {option}`preRun`, Pi and its tools,
                  and {option}`postRun`. A string names a prefix such as
                  `config.home.profileDirectory`, whose {file}`bin` is added the
                  same way. A systemd user service otherwise sees only the
                  user manager's `PATH`, which on a non-NixOS host leaves out
                  the Nix profile.
                '';
              };

              preRun = lib.mkOption {
                type = lib.types.lines;
                default = "";
                example = ''
                  curl -fsS https://example.com/status.json > status.json
                '';
                description = ''
                  Shell commands run before Pi, in `$PI_JOB_DIR`, a fresh
                  directory deleted when the run ends. Files written there can be
                  passed to Pi with a relative {option}`attachments` entry. Runs
                  with `set -euo pipefail`, and a failure ends the run before Pi
                  starts.

                  Writing a file named `skip` in `$PI_JOB_DIR` ends the run
                  successfully without Pi, for a run with nothing to do. Its
                  contents go to the journal as the reason. Nothing else
                  happens: no answer is written, {option}`postRun` does not
                  run, and a {option}`notify` job keeps its previous answer and
                  is not marked unread.
                '';
              };

              postRun = lib.mkOption {
                type = lib.types.lines;
                default = "";
                example = ''
                  cp "$PI_JOB_ANSWER" "$HOME/archive/$(date +%F).md"
                '';
                description = ''
                  Shell commands run after Pi succeeds, in `$PI_JOB_DIR`.
                  `$PI_JOB_ANSWER` names the file holding the answer:
                  {option}`output` when it is set, otherwise a file in
                  `$PI_JOB_DIR`. Runs with `set -euo pipefail`, and a failure
                  fails the unit. Not run when Pi or {option}`preRun` fails.
                '';
              };

              sessionDir = lib.mkOption {
                type = lib.types.nullOr lib.types.str;
                default = if config.notify then "${jobStateDir name}/sessions" else null;
                defaultText = lib.literalExpression ''
                  if notify then "''${config.xdg.stateHome}/pi-jobs/<name>/sessions" else null
                '';
                example = "/home/daniel/.local/state/pi-jobs/news";
                description = ''
                  Directory the run's session is saved in, passed to
                  `pi --session-dir`. Null runs with `--no-session`, so nothing
                  is kept.

                  `pi-job open <name>` reopens the newest session to carry on
                  from the answer. Outside `pi-job`, use
                  `pi --session <file>`: session file names start with their
                  creation time, so the last in sort order is the newest.
                  `pi --continue` finds it only when run from the job's
                  {option}`workingDirectory`, because it looks only at sessions
                  started in the current directory. The directory is not
                  pruned, so each run adds a session to it.
                '';
              };

              extraArgs = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                example = [
                  "--no-approve"
                  "--offline"
                ];
                description = ''
                  Extra arguments passed to `pi` after the generated ones and
                  ahead of the prompt, for anything the options above do not
                  cover.
                '';
              };
            };
          }
        )
      );
      default = { };
      example = lib.literalExpression ''
        {
          news = {
            enable = true;
            schedule = [ "*-*-* 07:00:00" ];
            prompt = "Summarise the top five Nix stories from the last day.";
            tools = [ "web_search" "fetch_content" ];
            output = "/home/daniel/notes/news.md";
          };
        }
      '';
      description = ''
        Scheduled Pi prompts, keyed by name. Each enabled entry becomes a
        `pi-job-<name>` systemd user service, plus a timer when it has a
        schedule.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !cfg.windowTrigger.enable || cfg.windowTrigger.model != null;
        message = ''
          pi.windowTrigger is enabled but pi.windowTrigger.model is null, so
          the trigger has no model to prompt. Set it, e.g.
          `pi.windowTrigger.model = "anthropic/claude-haiku-5-5";`.
        '';
      }
      {
        assertion = !cfg.windowTrigger.enable || lib.length windowTriggerDefinitions <= 1;
        message = ''
          pi.windowTrigger is enabled, and it defines pi.jobs.window-trigger, but
          that job is also defined elsewhere, so the two would merge into one.
          Rename the other job, or disable pi.windowTrigger. Definitions:
          ${lib.concatMapStringsSep "\n" (def: "  - ${def.file}") windowTriggerDefinitions}
        '';
      }
      {
        assertion = modellessJobs == [ ];
        message = ''
          pi.jobs has enabled jobs with no model to run: ${lib.concatStringsSep ", " modellessJobs}.
          Set pi.model as the fallback, or set `model` on each job.
        '';
      }
      {
        assertion = badJobNames == [ ];
        message = ''
          pi.jobs has names that cannot become systemd unit names: ${lib.concatStringsSep ", " badJobNames}.
          Names may contain only letters, digits, `-` and `_`.
        '';
      }
    ];

    home.packages = lib.optional (enabledJobs != { }) piJob;

    # The job defaults already leave out tools, MCP, skills, context files,
    # prompt templates, themes, thinking and the session. An empty system
    # prompt removes the last tokens the request does not need. The model is
    # passed as set, so a null one stays null and never becomes `pi.model`.
    pi.jobs.window-trigger = lib.mkIf cfg.windowTrigger.enable {
      enable = true;
      inherit (cfg.windowTrigger) schedule model;
      prompt = "hi";
      extraArgs = [
        "--system-prompt"
        ""
      ];
    };

    xdg.configFile = lib.optionalAttrs (enabledJobs != { }) {
      "fish/completions/pi-job.fish".text = jobCompletions;
    };

    programs.fish.interactiveShellInit = lib.mkIf (notifyJobs != { }) jobNotice;

    systemd.user = {
      services =
        lib.optionalAttrs (notifyJobs != { }) {
          "pi-job-failed@" = {
            Unit.Description = "Mark Pi job %i as failed";
            Service = {
              Type = "oneshot";
              ExecStart = "${markFailed} %i";
            };
          };
        }
        // lib.mapAttrs' (
          name: job:
          lib.nameValuePair "pi-job-${name}" {
            Unit = {
              Description = "Scheduled Pi job: ${name}";
              # A switch restarts an active unit whose definition changed, and
              # starting a oneshot blocks until it ends, so a switch during a
              # run would wait for the whole run. keep-old returns at once; the
              # new definition applies from the next run.
              X-SwitchMethod = "keep-old";
            }
            // lib.optionalAttrs job.notify {
              OnFailure = [ "pi-job-failed@${name}.service" ];
            };
            Service = {
              Type = "oneshot";
              ExecStart = mkJobScript name job;
            }
            // lib.optionalAttrs (job.workingDirectory != null) {
              WorkingDirectory = job.workingDirectory;
            };
          }
        ) enabledJobs;

      timers = lib.mapAttrs' (
        name: job:
        lib.nameValuePair "pi-job-${name}" {
          Unit.Description = "Pi job timer: ${name}";
          Timer = {
            OnCalendar = job.schedule;
            # Catches up a run missed while the machine was off.
            Persistent = true;
          };
          Install.WantedBy = [ "timers.target" ];
        }
      ) (lib.filterAttrs (_: job: job.schedule != [ ]) enabledJobs);
    };
  };
}
