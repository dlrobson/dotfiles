# Body of `pi-fallback`. fallback.nix prepends:
#   default_agent_dir  the agent directory this module configures
# shellcheck shell=bash disable=SC2154

auth=1
while [[ $# -gt 0 ]]; do
  case $1 in
    --no-auth)
      auth=0
      shift
      ;;
    --)
      shift
      break
      ;;
    -h | --help)
      cat <<'USAGE'
pi-fallback: run Pi from a freshly fetched nixpkgs with an empty agent directory.

Nothing this module generates is read: settings.json, mcp.json, AGENTS.md,
skills, prompts, themes, and the npm packages and extensions installed into
the directory. auth.json is copied so a provider that is already configured
keeps working. The directory is throwaway and deleted on exit, so no
session, extension install or fresh login outlives the run.

Usage: pi-fallback [--no-auth] [pi arguments...]

  --no-auth   Start with no credentials, to log in afresh. Useful when the
              credential itself is what is failing.

Needs network access (nixpkgs-unstable is fetched) and nix-shell on PATH.
USAGE
      exit 0
      ;;
    *) break ;;
  esac
done

if ! command -v nix-shell >/dev/null; then
  echo "pi-fallback: nix-shell is not on PATH" >&2
  exit 1
fi

dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT

# `PI_CODING_AGENT_DIR` wins when set, so a consumer that moved the agent
# directory still gets its credentials copied.
source_dir=${PI_CODING_AGENT_DIR:-$default_agent_dir}
if [[ $auth -eq 1 && -f $source_dir/auth.json ]]; then
  cp "$source_dir/auth.json" "$dir/auth.json"
  echo "pi-fallback: agent dir $dir, credentials copied from $source_dir/auth.json" >&2
else
  echo "pi-fallback: agent dir $dir, starting with no credentials" >&2
fi

# The branch, not this repo's pin: the pin built the install that is broken.
expr='let pkgs = import (fetchTarball "https://github.com/NixOS/nixpkgs/archive/nixpkgs-unstable.tar.gz") { }; in pkgs.mkShell { packages = [ pkgs.pi-coding-agent ]; }'

# `--run` takes one shell string, so quote each argument for it.
cmd="pi"
for arg in "$@"; do
  cmd+=" $(printf '%q' "$arg")"
done

PI_CODING_AGENT_DIR="$dir" nix-shell -E "$expr" --run "$cmd"
