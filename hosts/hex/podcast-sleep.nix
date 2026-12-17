{ pkgs, ... }:
let
  app = pkgs.callPackage ./podcast-sleep { };

  # Tailnet DNS name of this host; the feed is served here and nowhere else.
  baseUrl = "http://hex.tail75c8d4.ts.net:9130";
  stateDir = "/var/lib/podcast-sleep";
in
{
  users.groups.podcast-sleep = { };
  users.users.podcast-sleep = {
    isSystemUser = true;
    group = "podcast-sleep";
  };

  # Weekly: the show publishes daily, but listening does not keep that pace, so
  # one Sunday run renders the week's newest handful and drops everything older.
  systemd.services.podcast-sleep = {
    description = "Re-level the Boring History for Sleep feed";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      User = "podcast-sleep";
      Group = "podcast-sleep";
      StateDirectory = "podcast-sleep";
      StateDirectoryMode = "0755";
      ExecStart = "${app}/bin/podcast-sleep --feed https://anchor.fm/s/104e3eb08/podcast/rss --state-dir ${stateDir} --base-url ${baseUrl} --keep 5 --max-per-run 2";
      # 2 episodes × ~25 min of ffmpeg on this CPU.
      TimeoutStartSec = "6h";
      Nice = 10;
      IOSchedulingClass = "idle";
    };
    # A render takes up to an hour; a config switch must neither kill it nor
    # wait for it (switch-to-configuration would otherwise block on the restart).
    restartIfChanged = false;
    stopIfChanged = false;
  };

  systemd.timers.podcast-sleep = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "Sun *-*-* 04:15:00";
      RandomizedDelaySec = "15m";
      Persistent = true;
    };
  };

  # Static feed + audio. Range requests come free with nginx, which AntennaPod
  # needs to seek and to resume a download. Only /rss.xml and /audio/ are
  # reachable; the manifest and temp files stay private.
  services.nginx = {
    enable = true;
    virtualHosts.podcast-sleep = {
      listen = [
        {
          addr = "0.0.0.0";
          port = 9130;
        }
      ];
      root = stateDir;
      locations = {
        "/" = {
          return = "404";
        };
        "/rss.xml" = {
          extraConfig = "default_type application/rss+xml; add_header Cache-Control \"no-cache\";";
        };
        "/audio/".extraConfig = "add_header Cache-Control \"public, max-age=86400\";";
      };
    };
  };

  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ 9130 ];
}
