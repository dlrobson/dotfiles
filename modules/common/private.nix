{ lib, ... }:

{
  imports = [
    (lib.mkRemovedOptionModule [
      "private"
      "available"
    ] "Setting `private.dir` is what marks nixos-config-private as present.")
  ];

  options.private.dir = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = "Absolute path to nixos-config-private/, or null where it is not present.";
  };
}
