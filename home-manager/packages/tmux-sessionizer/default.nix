{ pkgs, ... }:
{
  home.packages = with pkgs; [
    tmux-sessionizer
  ];

  home.file.".config/tms/config.toml" = {
    text = ''
      [[search_dirs]]
      path = "/home/nthorne/src"
      depth = 2

      [[search_dirs]]
      path = "/home/nthorne/src/prototypes"
      depth = 2

      [[search_dirs]]
      path = "/home/nthorne/repos"
      depth = 2
    '';
  };

  programs.tmux.extraConfig = ''
    bind -N "Find or create tmux session" t display-popup -E "tms"
    bind -N "Switch tmux session" T display-popup -E "tms switch"
    bind -N "Choose tmux window" W display-popup -E "tms windows"
  '';
}
