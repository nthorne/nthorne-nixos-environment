{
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
  programs.tmux = {
    plugins = [
        {
          plugin = ext-tmux-which-key;
          extraConfig = ''
            set -g @which-key-key 'Space'
            set -g @which-key-width '70%'
          '';
        }
    ];
  };
}
