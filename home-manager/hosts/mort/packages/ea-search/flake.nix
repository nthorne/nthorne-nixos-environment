# For local development
{
  inputs = {
    nixpkgs.url = "nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };
  outputs =
    {
      nixpkgs,
      flake-utils,
      ...
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
        ea-search = pkgs.rustPlatform.buildRustPackage {
          pname = "ea-search";
          version = "0.1.0";
          src = ./.;
          cargoLock.lockFile = ./Cargo.lock;

          nativeBuildInputs = [ pkgs.pkg-config ];
          buildInputs = [ pkgs.sqlite ];
        };
        ea-diff = pkgs.writeShellApplication {
          name = "ea-diff";
          runtimeInputs = with pkgs; [
            ea-search
            diffutils
            git
            jq
          ];
          text = ''
            usage() {
              cat <<'EOF'
            Usage:
              ea-diff [OPTIONS] BASE TARGET
              ea-diff [OPTIONS] --show COMMIT

            Compare requirements in the .qea file changed between two Git revisions.
            --show compares COMMIT with its first parent.

            Options:
              --path PATH          Select a .qea file when multiple files changed
              --repo DIR           Git repository (default: current directory)
              --requirement REGEX  Filter requirement names (default: all)
              --truck-model REGEX  Filter truck models (default: all)
              -h, --help           Show this help
            EOF
            }

            fail() {
              printf 'ea-diff: %s\n' "$*" >&2
              exit 2
            }

            repo=.
            qea_path=
            requirement='.*'
            truck_model='.*'
            show_commit=
            positional=()

            while (($#)); do
              case "$1" in
                --show)
                  [[ $# -ge 2 ]] || fail '--show requires a commit'
                  show_commit=$2
                  shift 2
                  ;;
                --path)
                  [[ $# -ge 2 ]] || fail '--path requires a file path'
                  qea_path=$2
                  shift 2
                  ;;
                --repo)
                  [[ $# -ge 2 ]] || fail '--repo requires a directory'
                  repo=$2
                  shift 2
                  ;;
                --requirement|-r)
                  [[ $# -ge 2 ]] || fail '--requirement requires a regex'
                  requirement=$2
                  shift 2
                  ;;
                --truck-model|-t)
                  [[ $# -ge 2 ]] || fail '--truck-model requires a regex'
                  truck_model=$2
                  shift 2
                  ;;
                -h|--help)
                  usage
                  exit 0
                  ;;
                --)
                  shift
                  positional+=("$@")
                  break
                  ;;
                -*)
                  fail "unknown option: $1"
                  ;;
                *)
                  positional+=("$1")
                  shift
                  ;;
              esac
            done

            if [[ -n "$show_commit" ]]; then
              ((''${#positional[@]} == 0)) || fail 'use either --show COMMIT or BASE TARGET'
              target=$(git -C "$repo" rev-parse --verify --end-of-options "''${show_commit}^{commit}")
              base=$(git -C "$repo" rev-parse --verify --end-of-options "''${target}^")
            else
              ((''${#positional[@]} == 2)) || fail 'provide BASE TARGET or use --show COMMIT'
              base=$(git -C "$repo" rev-parse --verify --end-of-options "''${positional[0]}^{commit}")
              target=$(git -C "$repo" rev-parse --verify --end-of-options "''${positional[1]}^{commit}")
            fi

            tmpdir=$(mktemp -d)
            trap 'rm -rf -- "$tmpdir"' EXIT

            git -C "$repo" diff --name-only -z --no-renames "$base" "$target" -- > "$tmpdir/changed-paths"
            qea_paths=()
            while IFS= read -r -d $'\0' changed_path; do
              if [[ "''${changed_path,,}" == *.qea ]]; then
                qea_paths+=("$changed_path")
              fi
            done < "$tmpdir/changed-paths"

            if [[ -n "$qea_path" ]]; then
              qea_path="''${qea_path#./}"
              found=false
              for changed_path in "''${qea_paths[@]}"; do
                if [[ "$changed_path" == "$qea_path" ]]; then
                  found=true
                  break
                fi
              done
              [[ "$found" == true ]] || fail "$qea_path was not changed between these revisions"
            else
              case "''${#qea_paths[@]}" in
                1) qea_path=''${qea_paths[0]} ;;
                0) fail 'no changed .qea file found; specify --path' ;;
                *) printf 'ea-diff: multiple .qea files changed; specify --path:\n' >&2
                   printf '  %s\n' "''${qea_paths[@]}" >&2
                   exit 2
                   ;;
              esac
            fi

            git -C "$repo" show "$base:$qea_path" > "$tmpdir/before.qea"
            git -C "$repo" show "$target:$qea_path" > "$tmpdir/after.qea"

            ea-search "$tmpdir/before.qea" --format json \
              --requirement "$requirement" --truck-model "$truck_model" |
              jq --sort-keys 'sort_by(.ea_guid // .name) | map(.note |= split("\n"))' \
                > "$tmpdir/before.json"
            ea-search "$tmpdir/after.qea" --format json \
              --requirement "$requirement" --truck-model "$truck_model" |
              jq --sort-keys 'sort_by(.ea_guid // .name) | map(.note |= split("\n"))' \
                > "$tmpdir/after.json"

            status=0
            diff -u --label "$base:$qea_path" --label "$target:$qea_path" \
              "$tmpdir/before.json" "$tmpdir/after.json" || status=$?
            ((status <= 1)) || exit "$status"
            exit "$status"
          '';
        };
        ea-show = pkgs.writeShellApplication {
          name = "ea-show";
          runtimeInputs = [ ea-diff ];
          text = ''
            if (($# == 0)) || [[ "$1" == -h || "$1" == --help ]]; then
              printf 'Usage: ea-show COMMIT [OPTIONS]\n'
              printf 'Compare the commit with its first parent; OPTIONS are passed to ea-diff.\n'
              if (($# == 0)); then
                exit 2
              fi
              exit 0
            fi
            if [[ "$1" == -* ]]; then
              printf 'ea-show: expected COMMIT as the first argument\n' >&2
              exit 2
            fi
            commit=$1
            shift
            exec ea-diff --show "$commit" "$@"
          '';
        };
      in
      {
        packages = {
          default = ea-search;
          inherit ea-search ea-diff ea-show;
        };

        devShells.default = pkgs.mkShell {
          packages = with pkgs; [
            rustup
            pkg-config
          ];
          buildInputs = with pkgs; [
            sqlite
          ];
        };
      }
    );
}
