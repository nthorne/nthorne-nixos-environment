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

        bind -N "Search text in pane with tmux-fingers" f run -b "#{@fingers-cli} start #{pane_id}"
      '';
    }
  ];
}
