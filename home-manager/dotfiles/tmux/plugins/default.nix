{
  pkgs,
  lib,
  ...
}:
let
  # We filter out this file and anything that is not a nix file
  modulesFilter = lib.filterAttrs (
    name: value: value == "regular" && name != "default.nix" && (lib.strings.hasSuffix ".nix" name)
  );

  # Apply the filter to all files in the current directory
  nixModules = builtins.attrNames (modulesFilter (builtins.readDir ./.));
in
{
  # Convert all paths to absolute paths and import the modules
  imports = map (pth: ./. + "/${pth}") nixModules;

  config = {
    programs.tmux.plugins = with pkgs.tmuxPlugins; [
      fingers
      open
      sessionist
      vim-tmux-navigator
      yank
    ];
  };
}
