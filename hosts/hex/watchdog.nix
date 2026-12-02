# Unattended recovery from the hard hangs this box has been having.
#
# Three outages so far (2026-11-16 17:40, 2026-11-20 19:42, then again the next
# morning) all ended the same way: no clean shutdown, nothing in the journal, an
# unclean ext4 recovery on the next boot, and the only way back was a physical
# press of the power button. The second one was especially telling — the box
# stayed pingable for fourteen hours while writing nothing at all to disk, so
# the failure is a wedge in the kernel/IO path, not a power cut (the house meter
# and Home Assistant kept logging throughout).
#
# Two independent mechanisms now recover without a human:
#
#   * the iTCO hardware watchdog in the PCH — if the kernel stops petting it the
#     chip resets the machine, which is the only thing that works when the SoC
#     is wedged. Needs no userspace beyond PID1.
#   * kernel.panic = 10 — a kernel panic reboots after ten seconds rather than
#     sitting on the panic screen until someone notices.
#
# Both are checkable right after a switch:
#   systemctl show -p RuntimeWatchdogUSec      # expect 1min
#   sysctl kernel.panic                         # expect 10
# and a wedged box should come back on its own within a minute instead of
# waiting days for a button press.
#
# Worth remembering if hangs persist: the N2820 is Bay Trail, whose deep C-state
# erratum (VLP52, kernel bug 109051) is the classic cause of total freezes that
# leave nothing in the journal. It was left out while the evidence favoured the
# IO path; after four hangs in one day with smartctl clean and the panic policy
# silent, it is enabled as well — C6/C7 transitions are the one thing that
# matches "everything stops, nothing is logged".
#
# 2026-11-29 update: a fourth hang at 12:10:54 with the watchdog armed at 60 s,
# and this time smartctl came back clean an hour later, so the media is probably
# not what dies — the link/IO path is. That is precisely the case the hardware
# watchdog cannot rescue, which is why the kernel now gets told to panic on a
# wedged task instead (below). Next lever if hangs continue: `libata.force=noncq`
# and disabling fstrim, both of which exercise the path that keeps failing.
{ pkgs, ... }:
{
  # Hardware watchdog. PID1 pings it; a wedged kernel stops pinging and the PCH
  # resets the box. A userspace watchdog cannot help a hard wedge — this is the
  # only thing that can — so the timeout is short: 20 s is far above any
  # legitimate stall on this hardware and caps a freeze at half a minute.
  systemd.settings.Manager.RuntimeWatchdogSec = "20s";

  # Reboot ten seconds after a panic instead of hanging forever.
  boot.kernel.sysctl."kernel.panic" = 10;

  # Keep the SATA link out of low-power states.
  #
  # Every hang so far ends with the journal stopping mid-line, an unclean ext4
  # recovery on the next boot, and (reported twice now) "I/O error" lines on the
  # console — i.e. the kernel screaming about the disk while the disk-attached
  # journald can write none of it. ALPM lets the AHCI link gate its clock when
  # idle, and this combination (Bay Trail PCH + an Intel 535 with the
  # zeroaftertrim quirk) is a known source of link timeouts that never recover.
  #
  # 0 = max_performance, i.e. link power management off. Costs a fraction of a
  # watt on an always-on box; removes the state transition that keeps failing.
  #
  # The kernel parameter alone is not enough here: after a reboot the links still
  # reported `keep_firmware_settings`, so the driver-level default is being
  # ignored on this PCH. Pin it explicitly instead — the udev rule for hosts that
  # appear later, the unit for the ones present at boot.
  boot.kernelParams = [
    "ahci.mobile_lpm_policy=0"
    "intel_idle.max_cstate=1"
    # Without NCQ the kernel issues one command at a time per port, so a link
    # that stops answering shows up as a timeout instead of a wedged queue. This
    # is the cheapest test of "writes stop returning": if the freezes stop, the
    # queue/link path is implicated and the drive or the cable is the problem.
    "libata.force=noncq"
    # Cold reset on reboot. A warm reset leaves the 535 in a state this PCH's
    # firmware cannot enumerate: the next POST stops at "no bootable device
    # found" and only a physical power-on brings it back (2026-11-30 19:20). A
    # cold reset re-powers the SATA device first, so a reboot recovers by itself.
    "reboot=c"
  ];

  services.udev.extraRules = ''
    ACTION=="add|change", SUBSYSTEM=="scsi_host", KERNEL=="host*", ATTR{link_power_management_policy}="max_performance"
  '';

  systemd.services.hex-ahci-lpm = {
    description = "Pin SATA link power management to max_performance";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-udevd.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      # Only the port with a device on it accepts this; an unused AHCI port
      # answers EOPNOTSUPP, which is not a failure worth flagging.
      for f in /sys/class/scsi_host/host*/link_power_management_policy; do
        [ -e "$f" ] || continue
        host=$(basename "$(dirname "$f")")
        if echo max_performance >"$f" 2>/dev/null; then
          echo "$host: max_performance"
        else
          echo "$host: not supported (no device on this port) — left alone"
        fi
      done
      exit 0
    '';
  };

  # Keep the SSDs out of their own power-saving states.
  #
  # hdparm -B 255 disables APM (the drive's idle power policy) and -S 0 disables
  # standby, so the drive no longer decides to power down while the host is idle.
  # The kernel knobs above only cover host-initiated link states; a drive that
  # powers itself down and fails to come back is exactly the 2026-11-30 failure:
  # the journal stops mid-line at 19:35, and the reset that follows ends at
  # "no bootable device found" until the box is physically powered off and on.
  systemd.services.hex-ssd-power = {
    description = "Disable APM and standby on the SATA SSDs";
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      for d in /sys/block/sd*; do
        [ -e "$d/queue/rotational" ] || continue
        [ "$(cat "$d/queue/rotational")" = 0 ] || continue
        dev=/dev/$(basename "$d")
        if ${pkgs.hdparm}/bin/hdparm -B 255 -S 0 "$dev" >/dev/null; then
          echo "$dev: APM off, standby off"
        else
          echo "$dev: hdparm failed (drive may not support APM)"
        fi
      done
      exit 0
    '';
  };

  # Reboot when the root filesystem goes read-only.
  #
  # When the link dies mid-write, ext4 remounts / read-only. The box stays up in
  # a state that looks online and does nothing: journald can only print
  # "Read-only file system, message dropped" to the console, nothing can be
  # written again, and it never recovers on its own. That is the 2026-12-02
  # sequence (boots of 2-6 minutes, console full of dropped messages, no
  # journal for the failures at all).
  #
  # Watching the mount options turns that state into a reboot, and `reboot=c`
  # turns the reboot into a cold reset, which is what brings this drive back.
  #
  # Two deliberate limits: a root that is read-only five minutes after boot is
  # left alone (that is fsck/fstab, and rebooting would only loop), and one
  # reboot per boot — the counter is the process lifetime, so a drive that dies
  # on every boot reboots roughly once per boot until someone intervenes.
  systemd.services.hex-ro-watchdog = {
    description = "Reboot when the root filesystem goes read-only";
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" ];
    serviceConfig = {
      Type = "simple";
      Restart = "on-failure";
      RestartSec = "30s";
    };
    path = [
      pkgs.util-linux
      pkgs.coreutils
    ];
    script = ''
      say() {
        msg="$(date -Is) hex-ro-watchdog: $*"
        printf '%s\n' "$msg" >/dev/console 2>/dev/null
        printf '%s\n' "$msg"
      }
      # A write is the only reliable test: ext4 sets the superblock read-only on
      # error, which is not always reflected in the mount options. timeout(1)
      # keeps a dead device (write hangs in D state) from wedging the watchdog
      # itself instead of reporting the failure.
      root_writable() {
        if timeout 10 touch /.hex-ro-watchdog-probe 2>/dev/null; then
          rm -f /.hex-ro-watchdog-probe
          return 0
        fi
        return 1
      }

      for _ in $(seq 1 60); do
        root_writable && break
        sleep 5
      done
      if ! root_writable; then
        say "root still not writable five minutes after boot - not rebooting"
        exit 0
      fi
      say "watching / (writable)"

      fails=0
      while :; do
        sleep 5
        if root_writable; then
          fails=0
          continue
        fi
        fails=$((fails + 1))
        say "root write probe failed (''${fails}/2)"
        [ "$fails" -lt 2 ] && continue
        up=$(cut -d. -f1 /proc/uptime)
        if [ "$up" -lt 120 ]; then
          say "not writable at ''${up}s uptime - too early to reboot, waiting"
          sleep 300
          fails=0
          continue
        fi
        say "root filesystem is not writable - rebooting (cold reset)"
        systemctl reboot --force || echo b >/proc/sysrq-trigger
        sleep 120
        say "reboot did not take effect"
        fails=0
      done
    '';
  };

  # ...but a wedged box does not panic by itself, so give the kernel reasons to.
  # The 2026-11-29 outage (12:10:54, back only at 13:59 after a physical press)
  # is the proof: the iTCO watchdog was armed with a 60 s timeout and still did
  # not fire, and the journal stops mid-line with no shutdown target. That is
  # the shape of a dead IO path — processes blocked in D-state forever, nothing
  # reaching the watchdog, nothing written to disk.
  #
  # The hung-task detector turns that silence into a panic, and kernel.panic
  # turns the panic into a reboot ~70 s later:
  boot.kernel.sysctl = {
    "kernel.hung_task_panic" = 1;
    "kernel.hung_task_timeout_secs" = 60;
    # Same idea for CPU-side wedges: NMI/hard lockup and soft lockup both panic
    # instead of printing a warning nobody is watching.
    "kernel.nmi_watchdog" = 1;
    "kernel.softlockup_panic" = 1;
    "kernel.hardlockup_panic" = 1;
  };
}
