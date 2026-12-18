{
  pkgs,
  ...
}:
{
  programs.tmux.plugins = with pkgs.tmuxPlugins; [
    {
      plugin = fingers;
      extraConfig = ''
        set -g @fingers-skip-health-check '1'
      '';
    }
  ];
}
