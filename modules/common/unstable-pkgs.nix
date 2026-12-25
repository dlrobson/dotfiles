{
  lib,
  pkgs,
  ...
}:

let
  unstable = import (import ../../pins.nix).nixpkgs-unstable {
    config = {
      allowUnfree = true;
    };
    inherit (pkgs.stdenv.hostPlatform) system;
    overlays = [
      # fastmcp 3.4.7's tests fail against the unstable pin's dependencies: the
      # OAuth client storage snapshot gains an `issuer` field (mcp_1 1.30.0)
      # and the stateless proxy test no longer raises ToolError. mcp-nixos is
      # the only consumer here, so disable just those two upstream tests there.
      (_final: prev: {
        mcp-nixos = prev.mcp-nixos.override {
          python3Packages = prev.python3Packages.overrideScope (
            _pfinal: pprev: {
              fastmcp = pprev.fastmcp.overrideAttrs (old: {
                disabledTests = (old.disabledTests or [ ]) ++ [
                  "test_storage_data_structure"
                  "test_stateless_proxy"
                ];
              });
            }
          );
        };
      })
    ];
  };
in
{
  options = {
    unstablePkgs = lib.mkOption {
      type = lib.types.attrs;
      description = "Unstable nixpkgs packages";
      default = { };
    };
  };

  config = {
    unstablePkgs = unstable;
  };
}
