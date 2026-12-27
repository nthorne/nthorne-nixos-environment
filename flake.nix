# Test as eg.
#   nixos-rebuild build-vm --flake .#vimes-vm
{
  description = "Declares my host configurations";

  nixConfig = {
    extra-trusted-substituters = [
      "https://nix-community.cachix.org"
    ];
    extra-substituters = [
      "https://nix-community.cachix.org"
    ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ];
  };

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Nixvim deliberately pins its own nixpkgs and warns loudly if it follows
    # the system one; leave this input un-followed on purpose.
    nixvim.url = "github:nix-community/nixvim";

    stylix = {
      url = "github:nix-community/stylix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-secrets.url = "git+ssh://git@github.com/nthorne/nix-secrets.git?allRefs=true&ref=main";

    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-wsl = {
      url = "github:nix-community/nixos-wsl/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    robotcode = {
      url = "path:./home-manager/packages/robotcode/";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    ea-search-tools = {
      url = "path:./home-manager/hosts/mort/packages/ea-search/";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    hermes-agent.url = "github:NousResearch/hermes-agent";
  };
  outputs =
    {
      nixpkgs,
      home-manager,
      stylix,
      sops-nix,
      nixos-wsl,
      hermes-agent,
      ...
    }@inputs:
    let
      # Pin nixpkgs in the flake registry to what we use for the system
      pin-registries = _: {
        nix = {
          registry = {
            nixpkgs.flake = nixpkgs;
            nixpkgs-unstable.flake = nixpkgs;
          };
        };
      };

      system = "x86_64-linux";

      # The hermes-agent flake leaves `version` at its 0.0.0 default (a flake
      # source has no git tags), so the install stamp reports 0.0.0 and
      # version-gated features (Hermes Mobile push needs >= 0.23.6) refuse to
      # enable. Take the release version from the locked source's pyproject.
      hermes-agent-version =
        (builtins.fromTOML (builtins.readFile "${hermes-agent}/pyproject.toml")).project.version;

      # These are modules that are common across all my systems.
      common-modules = [
        ./nix-settings.nix
        ./stylix-settings.nix
        stylix.nixosModules.stylix
        pin-registries
        home-manager.nixosModules.home-manager
        {
          home-manager = {
            useGlobalPkgs = true;
            useUserPackages = true;
            users.nthorne = import ./home-manager/home.nix;

            sharedModules = [
              {
                stylix.autoEnable = true;
              }
            ];
          };
        }
      ];

      mkHostModules =
        {
          hostname,
          hostModule,
          extraModules ? [ ],
        }:
        common-modules
        ++ [ hostModule ]
        ++ extraModules
        ++ [
          {
            home-manager.extraSpecialArgs.flake-inputs = inputs // {
              inherit hostname system;
            };
          }
        ];

      vimes-modules = mkHostModules {
        hostname = "vimes";
        hostModule = ./configuration.nix;
        extraModules = [
          ./hosts/vimes/hardware-config/hardware-config-generated.nix
          ./hosts/vimes/adaptation.nix
          ./desktop.nix
          ./security-scan.nix
          sops-nix.nixosModules.sops
        ];
      };

      nixlaptop-modules = mkHostModules {
        hostname = "nixlaptop";
        hostModule = ./configuration.nix;
        extraModules = [
          ./hosts/laptop/hardware-configuration.nix
          ./hosts/laptop/adaptation.nix
          ./desktop.nix
          ./security-scan.nix
        ];
      };

      hex-modules = mkHostModules {
        hostname = "hex";
        hostModule = ./configuration.nix;
        extraModules = [
          ./hosts/hex/hardware-configuration.nix
          ./hosts/hex/adaptation.nix
          ./hosts/hex/hermes-admin.nix
          ./hosts/hex/podcast-sleep.nix
          ./security-scan.nix
          sops-nix.nixosModules.sops
          hermes-agent.nixosModules.default
          {
            services.hermes-agent.package = hermes-agent.packages.${system}.default.override {
              version = hermes-agent-version;
            };
          }
          {
            sops.defaultSopsFile = "${inputs.nix-secrets}/secrets.yaml";
            sops.age.keyFile = "/home/nthorne/.config/sops/age/keys.txt";
          }
        ];
      };

      mort-modules = mkHostModules {
        hostname = "mort";
        hostModule = ./hosts/mort/adaptation.nix;
        extraModules = [
          ./security-scan.nix
        ];
      };

      wifiDevice = "wlp0s20f3";

      mkConfig =
        {
          name,
          modules,
        }:
        {
          "${name}" = nixpkgs.lib.nixosSystem {
            system = "${system}";
            inherit modules;
          };
        };

      mkVmConfig =
        {
          name,
          modules,
          extraModules ? [ ],
        }:
        {
          "${name}-vm" = nixpkgs.lib.nixosSystem {
            system = "${system}";

            modules =
              modules
              ++ [
                (_: {
                  users.users."nthorne".password = "nthorne";
                  users.mutableUsers = false;
                })
              ]
              ++ extraModules;
          };
        };
    in
    {
      formatter.${system} = nixpkgs.legacyPackages.${system}.nixfmt-rfc-style;

      nixosConfigurations =
        mkConfig {
          name = "vimes";
          modules = vimes-modules;
        }
        // mkConfig {
          name = "nixlaptop";
          modules = nixlaptop-modules;
        }
        // mkConfig {
          name = "hex";
          modules = hex-modules;
        }
        // {
          "mort" = nixpkgs.lib.nixosSystem {
            system = "${system}";
            specialArgs = { inherit nixos-wsl; };
            modules = mort-modules;
          };
        }
        // mkVmConfig {
          name = "vimes";
          modules = vimes-modules;
          extraModules = [
            (_: {
              systemd.services = {
                "network-link-${wifiDevice}".wantedBy = nixpkgs.lib.mkForce [ ];
                "network-addresses-${wifiDevice}".wantedBy = nixpkgs.lib.mkForce [ ];
              };
            })
          ];
        }
        // mkVmConfig {
          name = "nixlaptop";
          modules = nixlaptop-modules;
        };
    };
}
