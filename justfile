default: build diff

build:
  nixos-rebuild build --flake .#  

diff:
  nvd diff /nix/var/nix/profiles/system result

assert_git_clean:
  test -z "$(git status --porcelain)"

tag_generation:
  #!/usr/bin/env bash
  set -euo pipefail
  # Read the current generation off the profile symlink instead of asking
  # `nix-env --list-generations`, so this also works where sudo is unavailable
  # (the Hermes agent's sandbox runs with NoNewPrivileges).
  generation=$(basename "$(readlink /nix/var/nix/profiles/system)" | sed -E 's/^system-([0-9]+)-link$/\1/')
  host=$(hostname)
  tag="${host}-${generation}"
  if ! git tag | grep -q "^${tag}$"; then
    git tag "${tag}"
  fi

# Switch this host to the config in the working tree, then tag the generation.
#
# Two paths, same result:
#   - an interactive shell: `nixos-rebuild switch` as before, sudo may prompt;
#   - a non-interactive caller on a host that declares the reviewed apply unit
#     (hex: the Hermes agent, NoNewPrivileges, cannot sudo at all): build the
#     toplevel, point ~/.hermes/hex-target at it and start that unit.
switch: assert_git_clean
  #!/usr/bin/env bash
  set -euo pipefail
  apply_unit=hex-apply
  if [ -t 0 ]; then
    nixos-rebuild switch --sudo --flake .#
  elif systemctl cat "${apply_unit}.service" >/dev/null 2>&1; then
    host=$(hostname)
    toplevel=$(nix build ".#nixosConfigurations.${host}.config.system.build.toplevel" --no-link --print-out-paths)
    case "$toplevel" in
      /nix/store/*-nixos-system-*) ;;
      *) echo "refusing: build produced $toplevel" >&2; exit 1 ;;
    esac
    target=${HERMES_HOME:-$HOME/.hermes}/hex-target
    ln -sfn "$toplevel" "$target"
    systemctl start "${apply_unit}"
  else
    echo "no terminal and no ${apply_unit}.service on $(hostname): run 'just switch' from an interactive shell" >&2
    exit 1
  fi
  rm -f result
  just tag_generation

test:
  nixos-rebuild test --sudo --flake .# && rm result

update:
  nix flake update --commit-lock-file --flake .#

push:
  git push --tags origin main

update_hex_containers:
  #!/usr/bin/env bash
  sudo systemctl stop \
    podman-openwebui.service \
    podman-searxng.service

  podman pull \
    docker.io/searxng/searxng:latest \
    ghcr.io/open-webui/open-webui:main

  sudo systemctl start \
    podman-searxng.service \
    podman-openwebui.service \
