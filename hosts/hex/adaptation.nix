{
  config,
  lib,
  pkgs,
  ...
}:
let
  private = /etc/nixos/private.nix;

  # Antigravity CLI worker binary.
  antigravity-cli = pkgs.stdenvNoCC.mkDerivation {
    pname = "antigravity-cli";
    version = "1.6.3";

    src = pkgs.fetchurl {
      url = "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.3-6436761342181376/linux-x64/cli_linux_x64.tar.gz";
      hash = "sha512-9UAH73qq/qNlNUWXgMRFD4a/N8QCUDqH2IA2NkVADqtj/aGfzy3rVeRRu/kBlo7OFZDmSKkeQ746wHIxTOEQTw==";
    };

    sourceRoot = ".";
    dontConfigure = true;
    dontBuild = true;

    nativeBuildInputs = [ pkgs.autoPatchelfHook ];
    buildInputs = [ pkgs.stdenv.cc.cc.lib ];

    installPhase = ''
      runHook preInstall
      install -Dm755 antigravity $out/bin/agy
      runHook postInstall
    '';

    meta.mainProgram = "agy";
  };

  # Cua computer-use driver, pinned to the version Hermes PM pins (0.82.1);
  # Hermes points at it via HERMES_CUA_DRIVER_CMD.
  cua-driver = pkgs.stdenvNoCC.mkDerivation {
    pname = "cua-driver";
    version = "0.82.1";

    src = pkgs.fetchurl {
      url = "https://github.com/trycua/cua/releases/download/cua-driver-rs-v0.82.1/cua-driver-rs-0.82.1-linux-x86_64-binary.tar.gz";
      hash = "sha256-DpvfttJjQuVYXC/VKIjecUQPEjEF0TVvJ4WJ+bgMrv0=";
    };

    sourceRoot = ".";
    dontConfigure = true;
    dontBuild = true;

    nativeBuildInputs = [ pkgs.autoPatchelfHook ];
    buildInputs = [
      pkgs.libxkbcommon
      pkgs.libX11
      pkgs.libXi
      pkgs.libXtst
      pkgs.stdenv.cc.cc.lib
    ];

    installPhase = ''
      runHook preInstall
      install -Dm755 cua-driver $out/bin/cua-driver
      runHook postInstall
    '';

    meta.mainProgram = "cua-driver";
  };
in
{
  imports = if builtins.pathExists private then [ private ] else [ ];

  networking = {
    hostName = "hex";

    # Enable container name DNS for all Podman networks.
    firewall.interfaces =
      let
        matchAll = if !config.networking.nftables.enable then "podman+" else "podman*";
      in
      {
        "${matchAll}".allowedUDPPorts = [ 53 ];

        # Hermes webapp (9120) and dashboard/desktop backend (9119). Both bind
        # 0.0.0.0 (the only non-loopback bind either listener accepts), so the
        # firewall is what keeps them tailnet-only.
        tailscale0.allowedTCPPorts = [
          9119
          9120
        ];
      };
  };

  # Cold reset on reboot. A warm reset leaves the SATA device in a state this
  # PCH's firmware cannot enumerate: the next POST stops at "no bootable device
  # found" and only a physical power-on brings it back. That is a firmware
  # quirk of the DN2820FYK, not the old drive, so it stays after the hang
  # workarounds in watchdog.nix were retired.
  boot.kernelParams = [ "reboot=c" ];

  boot.loader = {
    # Use the GRUB 2 boot loader.
    grub = {
      enable = true;

      # Define on which hard drive you want to install Grub.
      device = "/dev/sda"; # or "nodev" for efi only

      # A Memtest86+ entry, for the one check this box has never had. Boot it
      # once from the menu (`grub-reboot "Memtest86+"` sets it for the next
      # boot only) and let it run several passes; it does not exit by itself.
      memtest86.enable = true;
    };
  };

  systemd = {
    # nix.gc prunes by age only; hex takes a generation most days.
    services.hex-prune-generations = {
      description = "Drop all but the newest system generations";
      path = [ pkgs.nix ];
      environment.HOME = "/root";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.nix}/bin/nix-env -p /nix/var/nix/profiles/system --delete-generations +6";
      };
    };

    timers.hex-prune-generations = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "daily";
        RandomizedDelaySec = "30 min";
        Persistent = true;
      };
    };
  };

  # Weekly GC leaves the disk full for days after a rebuild.
  nix.gc = {
    dates = lib.mkForce "daily";
    options = lib.mkForce "--delete-older-than 14d";
  };

  # Lets GC drop shell-only toolchains — 39 GiB of them were pinned here.
  nix.settings.keep-outputs = lib.mkForce false;

  # Enable the OpenSSH daemon.
  services.openssh.enable = true;

  users.users.nthorne.extraGroups = [
    "docker"
    "dialout"
  ];

  # services.hermes-agent creates the hermes user; this only adds a group to
  # it. systemd-journal lets the agent read `journalctl -u hermes-agent`
  # itself instead of asking for log excerpts.
  users.users.hermes.extraGroups = [ "systemd-journal" ];

  # Systemd socket unit
  # systemd.sockets.open-webui = {
  #   enable = true;
  #   wantedBy = ["sockets.target"];
  #   socketConfig.ListenStream = 8080;
  # };

  virtualisation = {
    podman = {
      enable = true;
      autoPrune = {
        enable = true;
        flags = [ "--all" ];
      };
    };
    docker.enable = true;

    oci-containers = {
      backend = "podman";
      containers = {
        # openwebui = {
        #   image = "ghcr.io/open-webui/open-webui:main";
        #   ports = ["8080:8080"];
        #   volumes = [
        #     "openwebui:/app/backend/data"
        #   ];
        #   autoStart = true;

        #   extraOptions = ["--network=host"];
        # };
        # searxng = {
        #   image = "searxng/searxng";
        #   volumes = [
        #     "searxng:/etc/searxng"
        #   ];
        #   autoStart = true;

        #   extraOptions = ["--network=host"];

        #   environment = {
        #     BIND_ADDRESS = "0.0.0.0:8081";
        #     INSTANCE_NAME = "hex";
        #   };
        # };
      };
    };
  };

  programs.mosh.enable = true;

  # ── Hermes Agent ───────────────────────────────────────────────────────
  # https://hermes-agent.nousresearch.com/docs/getting-started/nix-setup
  services.hermes-agent = {
    enable = true;
    addToSystemPackages = true;
    extraDependencyGroups = [ "messaging" ];

    # git needs an ssh client for git+ssh remotes; the hermes service PATH
    # carries none of its own. Chromium comes from nixpkgs because the build
    # Hermes downloads itself is linked against a generic glibc and refuses to
    # start here ("Could not start dynamically linked executable"), which left
    # browser_exec unusable on this host. git-crypt is the smudge/clean filter
    # for the git-crypt'd Obsidian vault (~/src/notes): git re-executes it by
    # name, so it has to be on this PATH rather than fetched per invocation.
    # agy is the Antigravity CLI worker.
    # The rest are Bot Desktop: TigerVNC Xvnc and the Xfce core the screen
    # launcher starts (hermes computer-use screen status lists them).
    extraPackages = [
      pkgs.openssh
      pkgs.chromium
      pkgs.git-crypt
      antigravity-cli
      cua-driver
      pkgs.tigervnc
      pkgs.xfce.xfwm4
      pkgs.xfce.xfce4-panel
      pkgs.xfce.xfdesktop
      pkgs.xfce.xfce4-settings
      pkgs.xfce.xfce4-terminal
      pkgs.xorg.xauth
      pkgs.xorg.xdpyinfo
      pkgs.xorg.setxkbmap
      pkgs.xorg.xprop
      pkgs.xorg.xsetroot
      pkgs.xorg.xset
      pkgs.dbus
    ];

    settings = {
      model.default = "deepseek/deepseek-v4.1-flash-1214";

      # web_extract resolves extract_backend → backend → autodetect, so a pinned
      # `backend: ddgs` (search-only) made extraction fail here. ddgs stays the
      # search backend; an empty backend lets extract reach the keyless ring.
      web = {
        backend = "";
        search_backend = "ddgs";
      };

      # Nix evals and builds routinely pass the 180 s default.
      terminal.timeout = 600;

      # A finite turn cap truncates mid-task without warning; 0.75 emits one
      # model-visible wrap-up notice before it is hit.
      agent = {
        max_turns = 150;
        budget_warning_ratio = 0.75;
      };

      # Which browser browser_exec launches. Unset, Hermes picks its packaged
      # Chromium (unrunnable on NixOS); this is the first path it consults.
      browser.executable_path = "${pkgs.chromium}/bin/chromium";

      # Bot Desktop: show the agent's own browsing on its screen and bring the
      # screen up on the first computer_use / headed browser call.
      browser.headed = true;
      bot_desktop.auto_start = true;

      # Browser-hosted web app, served by the gateway's own HTTP listener.
      # The webapp accepts only a loopback or a wildcard bind; a wildcard
      # engages the dashboard sign-in gate, which the basic-auth provider
      # below satisfies from sops. The firewall limits the port to
      # tailscale0, so it is reachable at http://<tailnet-name>:9120 from
      # the tailnet and nowhere else.
      webapp = {
        enabled = true;
        host = "0.0.0.0";
        port = 9120;
      };

      # Destination for cron results and cross-platform messages. Declared here
      # because /sethome cannot persist it: a nixos-managed install refuses
      # config.yaml and .env writes ("managed by nixos"), so the command replies
      # success and saves nothing. Nix wins the activation merge either way.
      platforms.discord.home_channel = {
        platform = "discord";
        chat_id = "1568984574913028128";
        name = "general";
      };

      platforms.discord.require_mention = false;

      # Lets a new Eden thread read the channel's other threads. server_actions keeps the
      # discord tool read-only: fetch_messages is the only action it can call.
      platform_toolsets.discord = [
        "browser"
        "clarify"
        "code_execution"
        "computer_use"
        "connections"
        "cronjob"
        "delegation"
        "discord"
        "file"
        "image_gen"
        "memory"
        "session_search"
        "skills"
        "terminal"
        "todo"
        "tts"
        "vision"
        "web"
      ];

      discord.server_actions = [ "fetch_messages" ];

      # Destructive slash commands (/new, /clear, /undo) run without a confirm prompt.
      approvals.destructive_slash_confirm = false;

      platforms.discord.channel_overrides."1581238004737900635".system_prompt = ''
        In threads of this channel, before answering the first message of a new thread, load context
        from the rest of the Eden channel with the discord tool's fetch_messages: the parent channel
        1581238004737900635 and every thread listed for it in ~/.hermes/channel_directory.json
        (entries whose name contains '#eden-sx-31-winter-eden'; use the thread_id). Limit 50 messages each.
      '';

      # Chat verbosity on Discord: final answers only, no "💻 terminal …" bubble
      # per tool call. A hand edit to ~/.hermes/config.yaml does not survive an
      # activation (Nix wins the merge), so it belongs here.
      display.platforms.discord.tool_progress = "off";
    };

    # Secrets: rendered from sops-nix into a DOTENV file
    environmentFiles = [ config.sops.templates."hermes-env".path ];

    # Admin panel, and the backend Hermes Desktop attaches to. A separate
    # process from the gateway (unit hermes-backend) on its own port; it
    # reads the same HERMES_HOME, so the basic-auth provider in the env file
    # covers it as well. The wildcard bind is what engages that sign-in gate
    # and makes the Host-header check a no-op, and the firewall keeps 9119 on
    # tailscale0 only — same shape as the webapp above.
    backend = {
      mode = "dashboard";
      host = "0.0.0.0";
      port = 9119;
    };
  };

  # agy's bundled self-updater replaces its binary on every check; the store
  # copy is read-only, so the attempt just fails. Must be "true", not "1".
  systemd.services.hermes-agent.environment.AGY_CLI_DISABLE_AUTO_UPDATE = "true";

  # cua-driver is packaged here, not installed by Hermes PM (PM's download is a
  # generic-glibc binary NixOS refuses to start).
  systemd.services.hermes-agent.environment.HERMES_CUA_DRIVER_CMD = "${cua-driver}/bin/cua-driver";
  systemd.services.hermes-backend.environment.HERMES_CUA_DRIVER_CMD = "${cua-driver}/bin/cua-driver";

  # Hermes seeds its bundled skills into ~/.hermes/skills with shutil.copy2,
  # which preserves the source mode — and every Nix store path is read-only.
  # The copies therefore land 0555 and the agent's own skill_manage patch
  # (mkstemp beside the target, then rename) fails with EACCES, so a
  # self-improvement pass over a built-in skill silently logs a traceback and
  # loses the edit. Seeding happens inside the gateway's startup, which is
  # Type=simple and reports "started" before it runs, so a fixed delay is not
  # enough: chmod repeatedly for 30 s and let the idempotent pass catch
  # whichever iteration the files appear in. partOf re-runs this on a gateway
  # restart, which is when a version bump seeds the new skills.
  systemd.services.hermes-skills-writable = {
    description = "Make Hermes bundled-skill copies writable after seeding";
    after = [ "hermes-agent.service" ];
    partOf = [ "hermes-agent.service" ];
    wantedBy = [ "multi-user.target" ];
    path = [
      pkgs.coreutils
      pkgs.findutils
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      for _ in $(seq 1 15); do
        find /var/lib/hermes/.hermes/skills -type d ! -perm -u+w -exec chmod u+w {} + 2>/dev/null || true
        find /var/lib/hermes/.hermes/skills -type f ! -perm -u+w -exec chmod u+w {} + 2>/dev/null || true
        sleep 2
      done
    '';
  };

  sops = {
    # Each sops secret under the "hermes/" prefix in secrets.yaml
    secrets = {
      "hex/hermes/open_router_api_key" = { };
      "hex/hermes/discord_bot_token" = { };
      # Basic-auth credentials for the webapp's sign-in gate
      "hex/hermes/dashboard_password_hash" = { };
      "hex/hermes/dashboard_secret" = { };
      # Fine-grained PAT, Pull requests: write only, for `gh pr create`
      "hex/hermes/github_token" = { };
      # Backblaze B2 archive of the weekly Hermes backup, plus the password the
      # archive is encrypted with. These belong here and not in a hand-edited
      # .env: the env file below is regenerated from this template on every
      # start, so anything added by hand is silently lost on the next boot.
      "hex/hermes/hermes_backblaze_backup_key_id" = { };
      "hex/hermes/hermes_backblaze_backup_key_value" = { };
      "hex/hermes/hermes_backup_password" = { };
      # Agent email (openmail plugin): the plugin reads OPENMAIL_API_KEY from the
      # env, so it has to be rendered here like the other secrets.
      "hex/hermes/openmail_api_key" = { };
    };

    templates."hermes-env" = {
      owner = "hermes";
      group = "hermes";
      mode = "0400";
      content = ''
        OPENROUTER_API_KEY=${config.sops.placeholder."hex/hermes/open_router_api_key"}
        DISCORD_BOT_TOKEN=${config.sops.placeholder."hex/hermes/discord_bot_token"}
        # Without an allowlist the gateway connects and then denies everyone.
        DISCORD_ALLOWED_USERS=1402392313132482733
        HERMES_DASHBOARD_BASIC_AUTH_USERNAME=nthorne
        HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH=${
          config.sops.placeholder."hex/hermes/dashboard_password_hash"
        }
        HERMES_DASHBOARD_BASIC_AUTH_SECRET=${config.sops.placeholder."hex/hermes/dashboard_secret"}
        # gh reads GH_TOKEN itself; the PAT is scoped to Pull requests: write
        GH_TOKEN=${config.sops.placeholder."hex/hermes/github_token"}
        # OpenMail: the agent's own address. "hermes openmail setup" would write
        # this into .env, but that file is regenerated from here on every start.
        OPENMAIL_API_KEY=${config.sops.placeholder."hex/hermes/openmail_api_key"}
        # Weekly backup: rclone uses these for the B2 bucket, and the script
        # encrypts the archive with the password. Rendered here so a reboot
        # cannot drop them.
        HERMES_BACKBLAZE_BACKUP_KEY_ID=${
          config.sops.placeholder."hex/hermes/hermes_backblaze_backup_key_id"
        }
        HERMES_BACKBLAZE_BACKUP_KEY_VALUE=${
          config.sops.placeholder."hex/hermes/hermes_backblaze_backup_key_value"
        }
        HERMES_BACKUP_PASSWORD=${config.sops.placeholder."hex/hermes/hermes_backup_password"}
      '';
    };
  };
}
