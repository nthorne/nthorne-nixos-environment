{
  lib,
  ...
}:
{
  imports = [
    ./plugins
    ./options.nix
    ./keymaps.nix
  ];

  options = {
    tmux.codingagent = lib.mkOption {
      type = lib.types.str;
      default = "pi";
      description = "Which coding agent to use in tmux bindings (default: pi)";
    };
  };

  config = {
    programs.tmux = {
      enable = true;
    };
  };
}
