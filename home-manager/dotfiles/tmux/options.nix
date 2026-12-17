_: {
  programs.tmux.extraConfig = ''
    #reduce the command delay
    set -s escape-time 1

    # use 256 color display
    set -g default-terminal "screen-256color"

    set -g status-right-length 64

    # Monitor activity in other windows
    setw -g monitor-activity on
    set -g visual-activity on

    # recommended by vim.health
    set -g focus-events on

    # Put some useful information on status bar
    set -g status-right "#[attr=bright]#[fg=orange]#([ $(tmux show-option -qv key-table) = 'off' ] && echo 'Prefix OFF|')CPU: #{cpu_percentage}|BATTERY: #(cat /sys/class/power_supply/BAT*/capacity)%#[fg=yellow]|load:#(cut -d' ' -f1-3 /proc/loadavg)|#[attr=bright]#[fg=green]#(date +'%Y-%m-%d %H:%M')"

    # Set a decent status bar refresh rate
    set -g status-interval 3

    # Mostly for pi
    set -g extended-keys on
    set -g extended-keys-format csi-u
    set -g set-clipboard on

    set-option -g display-time 4000

    set-option -g detach-on-destroy on

    # I often get black on black for pane numbers, so let's set a bright color for them
    set -g display-panes-active-colour "#fabd2f" # gruvbox yellow
    set -g display-panes-colour "#a89984"        # gruvbox muted gray
  '';
}
