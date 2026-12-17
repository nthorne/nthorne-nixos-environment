{
  config,
  lib,
  pkgs,
  ...
}:
let
  ext-tmux-which-key = pkgs.tmuxPlugins.mkTmuxPlugin {
    pluginName = "tmux-which-key";
    rtpFilePath = "tmux-which-key.tmux";
    version = "2026-05-19";
    src = pkgs.fetchFromGitHub {
      owner = "kaiiserni";
      repo = "tmux-which-key";
      rev = "23edfeecdf09f02ba23ab5d8423bd7ea919ccda3";
      sha256 = "sha256-tM8X6uBZxWnHQBfgGTw3Q4uGNtU0aWGU/FDKVxa4N3Y=";
    };
    postPatch = ''
      substituteInPlace scripts/which-key.sh \
        --replace-fail \
        "sed 's/^\([^ ]*\) */N\t\1\t/'" \
        "sed 's/^[^ ]*  *\([^ ]*\) */N\t\1\t/'"
    '';
  };
in
{
  options = {
    tmux.codingagent = lib.mkOption {
      type = lib.types.str;
      default = "pi";
      description = "Which coding agent to use in tmux bindings (default: pi)";
    };
  };

  config = {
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

    programs.tmux = {
      enable = true;

      plugins = with pkgs.tmuxPlugins; [
        cpu
        fingers
        open
        sessionist
        vim-tmux-navigator
        yank

        {
          plugin = ext-tmux-which-key;
          extraConfig = ''
            set -g @which-key-key 'Space'
            set -g @which-key-width '70%'
          '';
        }
      ];

      extraConfig = ''
        # Set prefix to good old C-a to avoid confusion
        set -g prefix C-a
        unbind C-b

        #reduce the command delay
        set -s escape-time 1

        bind -N "Send prefix to nested tmux" C-a send-prefix

        # Rebind new-window to get the default-path behavior
        bind -N "New window in current directory" c new-window -c '#{pane_current_path}'
        # "up" path new pane strategy
        bind -N "New window in parent directory" u new-window -c '#{pane_current_path}/..'
        # "home" path new pane strategy
        bind -N "New window in home directory" h new-window -c '~'

        # Define saner window splitting keys
        bind -N "Split pane horizontally" | split-window -c '#{pane_current_path}' -h
        bind -N "Split pane vertically" - split-window -c '#{pane_current_path}' -v

        # Vim-like movement between panes..
        bind -N "Move to left pane" h select-pane -L
        bind -N "Move to pane below" j select-pane -D
        bind -N "Move to pane above" k select-pane -U
        bind -N "Move to right pane" l select-pane -R

        # .. and between windows
        bind -N "Select previous window" -r C-h select-window -t :-
        bind -N "Select next window" -r C-l select-window -t :+

        # .. and for resizing panes
        bind -N "Resize pane left" -r H resize-pane -L 5
        bind -N "Resize pane down" -r J resize-pane -D 5
        bind -N "Resize pane up" -r K resize-pane -U 5
        bind -N "Resize pane right" -r L resize-pane -R 5

        bind -N "Open pane resize table" -T prefix R switch-client -T pane-resize-table
        bind -N "Set pane width to 30%" -T pane-resize-table 3 resize-pane -x 30%
        bind -N "Set pane width to 70%" -T pane-resize-table 7 resize-pane -x 70%

        # Use vim-ish copy-mode
        unbind [
        unbind ]
        bind -N "Enter copy mode" Escape copy-mode
        bind -N "Paste buffer" p paste-buffer
        bind-key -T copy-mode-vi -N "Begin selection" 'v' send -X begin-selection
        bind-key -T copy-mode-vi -N "Copy selection" 'y' send -X copy-selection

        # Fast cd to git root
        bind -N "Paste current Git repository root" C-g run "tmux set-buffer \"$(git rev-parse --show-toplevel)\"; tmux paste-buffer"

        # Clipboard interaction
        bind -N "Copy tmux buffer to system clipboard" C-y run "tmux save-buffer - | wl-copy"
        bind -N "Paste system clipboard" C-p run "tmux set-buffer \"$(wl-paste -n)\"; tmux paste-buffer"

        bind -N "Toggle pane logging" P pipe-pane -o "cat >>~/#W.log"\; display "Toggled logging to ~/#W.log"

        # Use § to toggle prefix key; makes working in nested tmux sessions a lot nicer.
        bind -N "Disable tmux prefix" -T root § \
          set prefix None \;\
          set key-table off \;\
          if -F '#{pane_in_mode}' 'send-keys -X cancel' \;\
          refresh-client -S \;\

        bind -N "Re-enable tmux prefix" -T off § \
          set -u prefix \;\
          set -u key-table \;\
          set -u status-style \;\
          set -u window-status-current-style \;\
          set -u window-status-current-format \;\
          refresh-client -S

        bind -N "Toggle synchronized panes" s setw synchronize-pane

        # Quick and dirty file pickers. C-d for directories, C-f for files, and C-h for both, but starting in my home directory with absolute paths.
        bind-key -N "Find directory in current path" C-d display-popup -d '#{pane_current_path}' -E '${lib.getExe pkgs.fd} -t d | ${lib.getExe pkgs.fzf} | tmux load-buffer - ' \; paste-buffer -d
        bind-key -N "Find file in current path" C-f display-popup -d '#{pane_current_path}' -E '${lib.getExe pkgs.fd} -t f | ${lib.getExe pkgs.fzf} | tmux load-buffer - ' \; paste-buffer -d
        bind-key -N "Find file or directory from home" C-h display-popup -d '/home/nthorne' -E '${lib.getExe pkgs.fd} -a | ${lib.getExe pkgs.fzf} | tmux load-buffer - ' \; paste-buffer -d

        # Window switching
        bind -N "Select last window" Tab last-window

        # Open AI agent keybindings: prefix+i to open the agent binding table ..
        bind -N "Open coding-agent key table" -T prefix i switch-client -T coding-agent-table
        # .. and then | for horizontal split, - for vertical split, and p for popup.
        bind -N "Open coding agent in horizontal split" -T coding-agent-table | split-window -h -c '#{pane_current_path}' -p 40 '${config.tmux.codingagent}'
        bind -N "Open coding agent in vertical split" -T coding-agent-table - split-window -v -c '#{pane_current_path}' -p 40 '${config.tmux.codingagent}'
        bind -N "Open coding agent in popup" -T coding-agent-table p display-popup -E -d '#{pane_current_path}' -w 80% -h 80% '${config.tmux.codingagent}'

        bind -N "Send Ctrl-D to all other panes" b confirm-before -p "Send Ctrl-d to all panes? (y/n)" "run tmux-boom"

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

        setw -g mode-keys vi

        # Mostly for pi
        set -g extended-keys on
        set -g extended-keys-format csi-u
        set -g set-clipboard on

        set-option -g display-time 4000

        set-option -g detach-on-destroy on

        set -g @fingers-skip-health-check '1'

        run-shell ${pkgs.tmuxPlugins.cpu}/share/tmux-plugins/cpu/cpu.tmux

        bind -N "Search text in pane with tmux-fingers" f run -b "#{@fingers-cli} start #{pane_id}"

        # I often get black on black for pane numbers, so let's set a bright color for them
        set -g display-panes-active-colour "#fabd2f" # gruvbox yellow
        set -g display-panes-colour "#a89984"        # gruvbox muted gray
      '';
    };
  };
}
