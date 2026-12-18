{
  pkgs,
  ...
}:
{
  programs.tmux.plugins = with pkgs.tmuxPlugins; [
    {
      plugin = fingers;
    }
  ];
}
