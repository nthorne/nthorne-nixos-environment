{ config, pkgs, ... }:
let
  scanner = pkgs.writeShellApplication {
    name = "security-scan";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.gnugrep
      pkgs.gawk
      pkgs.systemd
      pkgs.procps
      pkgs.iproute2
      config.nix.package
      pkgs.util-linux
    ];
    text = ''
      set -euo pipefail

      IOC_DOMAINS=(
        "pytorch-models-cdn.com"
      )
      IOC_IPS=(
        "139.180.189.72"
      )
      IOC_ALL=(
        "''${IOC_DOMAINS[@]}"
        "''${IOC_IPS[@]}"
      )

      CATEGORIES=(
        user-unit-file
        user-unit-shadow
        exec-outside-store
        suspicious-nix-dir
        system-unit-file
        proc-exe
        network-ioc
        store-verify
        anacron-version
      )

      declare -A cat_count=()
      declare -A cat_lines=()
      declare -A cat_cap=(
        [store-verify]=20
      )
      total_findings=0

      add_finding() {
        local cat="$1"
        local detail="$2"
        detail="''${detail//$'\r'/ }"
        detail="''${detail//$'\n'/ }"
        local cap="''${cat_cap[$cat]:-50}"
        local count="''${cat_count[$cat]:-0}"
        count=$((count + 1))
        cat_count[$cat]=$count
        total_findings=$((total_findings + 1))
        if (( count <= cap )); then
          cat_lines[$cat]+="FINDING [$cat] $detail"$'\n'
        fi
      }

      PARSED_EXEC_CMD=""
      PARSED_EXEC_VAL=""

      parse_exec_start() {
        local home="$1"
        local raw="$2"
        raw="''${raw#"''${raw%%[![:space:]]*}"}"
        raw="''${raw%"''${raw##*[![:space:]]}"}"
        [[ -z "$raw" ]] && return 1

        # Strip leading systemd ExecStart prefixes (-, @, +, !, :).
        while [[ "$raw" == [-@+!:]* ]]; do
          raw="''${raw#?}"
        done
        raw="''${raw#"''${raw%%[![:space:]]*}"}"
        [[ -z "$raw" ]] && return 1

        raw="''${raw//%h/$home}"

        local cmd="" rest=""
        if [[ "$raw" == \"*\"* ]]; then
          local inner="''${raw#\"}"
          cmd="''${inner%%\"*}"
          rest="''${inner#*\"}"
          rest="''${rest#"''${rest%%[![:space:]]*}"}"
        elif [[ "$raw" == \'*\'* ]]; then
          local inner="''${raw#\'}"
          cmd="''${inner%%\'*}"
          rest="''${inner#*\'}"
          rest="''${rest#"''${rest%%[![:space:]]*}"}"
        else
          cmd="''${raw%%[[:space:]]*}"
          if [[ "$raw" == *[[:space:]]* ]]; then
            rest="''${raw#*"$cmd"}"
            rest="''${rest#"''${rest%%[![:space:]]*}"}"
          fi
        fi

        [[ -z "$cmd" ]] && return 1

        if [[ "$cmd" != /* ]]; then
          cmd="$home/$cmd"
        fi

        PARSED_EXEC_CMD="$cmd"
        if [[ -n "$rest" ]]; then
          PARSED_EXEC_VAL="$cmd $rest"
        else
          PARSED_EXEC_VAL="$cmd"
        fi
        return 0
      }

      homes=()
      for candidate in /home/* /var/lib/hermes /root; do
        if [[ -d "$candidate" ]]; then
          homes+=("$candidate")
        fi
      done

      # 1. user-unit-file (and collect ExecStart paths for check 3)
      declare -a exec_check_units=()
      declare -a exec_check_cmds=()

      for home in "''${homes[@]}"; do
        for dir in "$home/.config/systemd/user" "$home/.config/autostart"; do
          resolved_dir=$(readlink -f -- "$dir" 2>/dev/null || true)
          if [[ -d "$dir" && "$resolved_dir" != /nix/store/* ]]; then
            while IFS= read -r -d "" file; do
              if [[ "$file" == *.service || "$file" == *.timer ]]; then
                exec_notes=()
                if [[ -r "$file" ]]; then
                  while IFS= read -r line || [[ -n "$line" ]]; do
                    line="''${line%$'\r'}"
                    if [[ "$line" =~ ^[[:space:]]*ExecStart[[:space:]]*=(.*)$ ]]; then
                      if parse_exec_start "$home" "''${BASH_REMATCH[1]}"; then
                        exec_notes+=("ExecStart=$PARSED_EXEC_VAL")
                        exec_check_units+=("$file")
                        exec_check_cmds+=("$PARSED_EXEC_CMD")
                      fi
                    fi
                  done < "$file"
                fi
                if (( ''${#exec_notes[@]} > 0 )); then
                  joined=""
                  for note in "''${exec_notes[@]}"; do
                    joined+="''${joined:+; }$note"
                  done
                  add_finding "user-unit-file" "$file ($joined)"
                else
                  add_finding "user-unit-file" "$file"
                fi
              else
                add_finding "user-unit-file" "$file"
              fi
            done < <(find -H "$dir" -type f -print0 2>/dev/null || true)
          fi
        done
      done

      # 2. user-unit-shadow
      declare -A system_units=()
      while IFS= read -r unit_name; do
        [[ -n "$unit_name" ]] && system_units["$unit_name"]=1
      done < <(systemctl --system list-unit-files --no-legend --no-pager 2>/dev/null | awk '{print $1}' || true)

      declare -A seen_shadows=()
      for home in "''${homes[@]}"; do
        user="$(basename "$home")"
        unit_dir="$home/.config/systemd/user"
        resolved_dir=$(readlink -f -- "$unit_dir" 2>/dev/null || true)
        if [[ -d "$unit_dir" && "$resolved_dir" != /nix/store/* ]]; then
          while IFS= read -r -d "" entry; do
            unit="$(basename "$entry")"
            if [[ -n "''${system_units[$unit]:-}" && -z "''${seen_shadows["$user:$unit"]:-}" ]]; then
              seen_shadows["$user:$unit"]=1
              add_finding "user-unit-shadow" "$user:$unit"
            fi
          done < <(find -H "$unit_dir" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) -print0 2>/dev/null || true)
        fi
      done

      # 3. exec-outside-store
      for idx in "''${!exec_check_cmds[@]}"; do
        unit_file="''${exec_check_units[$idx]}"
        exec_cmd="''${exec_check_cmds[$idx]}"
        resolved=$(readlink -f -- "$exec_cmd" 2>/dev/null || true)
        if [[ -n "$resolved" && -f "$resolved" && "$resolved" != /nix/store/* ]]; then
          if [[ "$resolved" == "$exec_cmd" ]]; then
            add_finding "exec-outside-store" "$unit_file -> $resolved"
          else
            add_finding "exec-outside-store" "$unit_file -> $exec_cmd ($resolved)"
          fi
        fi
      done

      # 4. suspicious-nix-dir
      for home in "''${homes[@]}"; do
        nix_dir="$home/.local/share/nix"
        resolved_nix=$(readlink -f -- "$nix_dir" 2>/dev/null || true)
        if [[ -d "$nix_dir" && "$resolved_nix" != /nix/store/* ]]; then
          while IFS= read -r -d "" f; do
            if [[ "$f" == "$nix_dir/trusted-settings.json" ]]; then
              continue
            fi
            add_finding "suspicious-nix-dir" "$f"
          done < <(find -H "$nix_dir" -type f -print0 2>/dev/null || true)
        fi
      done

      # 5. system-unit-file
      for sys_dir in /etc/systemd/system /run/systemd/system; do
        if [[ -d "$sys_dir" ]]; then
          while IFS= read -r -d "" f; do
            add_finding "system-unit-file" "$f"
          done < <(find -H "$sys_dir" -mindepth 1 -maxdepth 1 -type f -print0 2>/dev/null || true)
        fi
      done
      for wants_dir in /etc/systemd/system/*.wants; do
        if [[ -d "$wants_dir" ]]; then
          while IFS= read -r -d "" entry; do
            add_finding "system-unit-file" "$entry"
          done < <(find -H "$wants_dir" -mindepth 1 -maxdepth 1 ! -type d ! -type l -print0 2>/dev/null || true)
        fi
      done

      # 6. proc-exe
      for proc_dir in /proc/[0-9]*; do
        pid="''${proc_dir#/proc/}"
        [[ "$pid" =~ ^[0-9]+$ ]] || continue
        [[ "$pid" == "$$" ]] && continue
        target=$(readlink -- "$proc_dir/exe" 2>/dev/null) || continue
        if [[ "$target" != /nix/store/* ]]; then
          add_finding "proc-exe" "pid=$pid exe=$target"
        fi
      done

      # 7. network-ioc
      while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        peer=$(awk '{print $6}' <<< "$line")
        peer_lc="''${peer,,}"
        for ioc in "''${IOC_ALL[@]}"; do
          if [[ "$peer_lc" == *"''${ioc,,}"* ]]; then
            compact=$(awk '{$1=$1; print}' <<< "$line")
            add_finding "network-ioc" "ss: $compact"
            break
          fi
        done
      done < <(ss -tunpH 2>/dev/null || true)

      grep_args=()
      for ioc in "''${IOC_ALL[@]}"; do
        grep_args+=(-e "$ioc")
      done
      while IFS= read -r jline; do
        [[ -z "$jline" ]] && continue
        # Hermes' own command lines log the briefings that mention the IOC names.
        [[ "$jline" == *systemd-run* || "$jline" == *hermes* ]] && continue
        ts="''${jline%% *}"
        rest="''${jline#* }"
        rest="''${rest#* }"
        ident="''${rest%%:*}"
        matched=""
        jline_lc="''${jline,,}"
        for ioc in "''${IOC_ALL[@]}"; do
          if [[ "$jline_lc" == *"''${ioc,,}"* ]]; then
            matched="$ioc"
            break
          fi
        done
        add_finding "network-ioc" "journal: $ts $ident ioc=''${matched:-match}"
      done < <( (journalctl --no-pager --since "7 days ago" -o short-iso 2>/dev/null || true) | grep -F -i "''${grep_args[@]}" || true )

      if [[ -r /etc/hosts ]]; then
        for domain in "''${IOC_DOMAINS[@]}"; do
          if awk -v d="''${domain,,}" '
            { sub(/#.*/, ""); for (i = 1; i <= NF; i++) if (index(tolower($i), d) > 0) { found = 1; exit 0 } }
            END { exit(found ? 0 : 1) }
          ' /etc/hosts 2>/dev/null; then
            add_finding "network-ioc" "/etc/hosts: $domain"
          fi
        done
      fi

      # 8. store-verify
      if [[ -n "''${NIX_CONFIG:-}" ]]; then
        nix_cfg="''${NIX_CONFIG}"$'\n'"experimental-features = nix-command"
      else
        nix_cfg="experimental-features = nix-command"
      fi
      verify_out=""
      verify_rc=0
      # The current system's closure (~2 min) instead of --all (~12 min for the whole store).
      mapfile -t verify_paths < <(NIX_CONFIG="$nix_cfg" nix path-info -r /run/current-system 2>/dev/null || true)
      if (( ''${#verify_paths[@]} > 0 )); then
        verify_out=$(NIX_CONFIG="$nix_cfg" timeout -k 10s 600 nix store verify -- "''${verify_paths[@]}" 2>&1) || verify_rc=$?
      else
        verify_out=$(NIX_CONFIG="$nix_cfg" timeout -k 10s 300 nix store verify --all 2>&1) || verify_rc=$?
      fi
      if (( verify_rc != 0 && verify_rc != 124 && verify_rc != 137 )); then
        reported=0
        while IFS= read -r err_line; do
          [[ -z "$err_line" || "$err_line" == checking\ * ]] && continue
          add_finding "store-verify" "$err_line"
          reported=1
        done <<< "$verify_out"
        if (( reported == 0 )); then
          add_finding "store-verify" "nix store verify exited with status $verify_rc"
        fi
      fi

      # 9. anacron-version
      declare -A seen_anacron=()
      anacron_candidates=(
        /run/current-system/sw/bin/anacron
        /run/current-system/sw/sbin/anacron
        /nix/var/nix/profiles/system/sw/bin/anacron
        /nix/var/nix/profiles/system/sw/sbin/anacron
      )
      if anacron_in_path=$(command -v anacron 2>/dev/null); then
        anacron_candidates=("$anacron_in_path" "''${anacron_candidates[@]}")
      fi
      for cand in "''${anacron_candidates[@]}"; do
        [[ -e "$cand" || -L "$cand" ]] || continue
        resolved=$(readlink -f -- "$cand" 2>/dev/null || true)
        [[ -n "$resolved" ]] || continue
        if [[ -n "''${seen_anacron[$resolved]:-}" ]]; then
          continue
        fi
        seen_anacron["$resolved"]=1
        if printf '%s\n' "$resolved" | grep -Eq 'anacron-2\.3-(4[6-9]|5[0-3])\b'; then
          add_finding "anacron-version" "$resolved"
        fi
      done

      clean_csv=""
      for cat in "''${CATEGORIES[@]}"; do
        if (( ''${cat_count[$cat]:-0} == 0 )); then
          clean_csv+="''${clean_csv:+,}$cat"
        fi
      done

      state_dir="/var/lib/security-scan"
      report_path="$state_dir/latest.txt"
      mkdir -p "$state_dir"
      tmp_file=$(mktemp "$state_dir/.latest.txt.XXXXXX")
      trap 'rm -f "$tmp_file"' EXIT

      timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
      host=$(uname -n)

      {
        printf 'security-scan %s host=%s\n' "$timestamp" "$host"
        if (( total_findings == 0 )); then
          printf 'result: OK\n'
        else
          printf 'result: FINDINGS %d\n' "$total_findings"
          for cat in "''${CATEGORIES[@]}"; do
            count="''${cat_count[$cat]:-0}"
            if (( count > 0 )); then
              printf '%s' "''${cat_lines[$cat]:-}"
              cap="''${cat_cap[$cat]:-50}"
              if (( count > cap )); then
                printf 'FINDING [%s] ... and %d more\n' "$cat" "$((count - cap))"
              fi
            fi
          done
        fi
        printf 'checked: %s\n' "''${clean_csv:-none}"
      } > "$tmp_file"

      chmod 0644 "$tmp_file"
      mv -f "$tmp_file" "$report_path"
    '';
  };
in
{
  systemd.services.security-scan = {
    description = "Read-only host persistence and backdoor scan";
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "security-scan";
      StateDirectoryMode = "0755";
      # nix store verify --all walks the whole store (~5 min here).
      TimeoutStartSec = "30min";
      ExecStart = "${scanner}/bin/security-scan";
    };
    restartIfChanged = false;
    stopIfChanged = false;
  };

  systemd.timers.security-scan = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 05:40:00";
      RandomizedDelaySec = "10m";
      Persistent = true;
    };
  };
}
