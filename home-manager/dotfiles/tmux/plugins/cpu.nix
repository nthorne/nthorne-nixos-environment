{
  pkgs,
  ...
}:
{
  programs.tmux.plugins = with pkgs.tmuxPlugins; [
    {
      plugin = cpu;
      extraConfig = ''
        run-shell ${cpu}/share/tmux-plugins/cpu/cpu.tmux
      '';
    }
  ];
}
