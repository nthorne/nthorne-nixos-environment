{
  pkgs,
  ...
}:
{
  home.packages = with pkgs; [
    (writeShellScriptBin "tmux-boom" ''
      # Send Ctrl-d to all panes, except the current one.
      # Anything that does not terminate on EOF will need to be shut down manually.
      current_pane=$(tmux display-message -p '#{pane_id}')
      for pane in $(tmux list-panes -a -F '#{pane_id}'); do
        if [[ "$pane" != "$current_pane" ]]; then
          tmux send-keys -t "$pane" C-d
        fi
      done
    '')
  ];
  programs.tmux.extraConfig = ''
    bind -N "Send Ctrl-D to all other panes" b confirm-before -p "Send Ctrl-d to all panes? (y/n)" "run tmux-boom"
  '';
}
