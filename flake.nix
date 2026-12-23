{
  description = "Quan's dotfiles";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Immutable public stable release. Evaluation and builds need no credentials.
    rex-linux = {
      url = "https://pkgs.superlogical.com/rex/nix/stable/1.0.1.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, home-manager, nix-darwin, nixos-wsl, rex-linux, ... }:
    let
      machine = import ./config/host.nix;
      overlays = [
        (final: _prev: {
          # Select the pinned upstream runtime; no security source override.
          nodejs = final.nodejs_26;
          nodejs-slim = final.nodejs-slim_26;
          obsidian-headless = final.callPackage ./packages/obsidian-headless.nix { };
          pi-agent = final.callPackage ./packages/pi-agent.nix { };
          pi-extensions = final.callPackage ./packages/pi-extensions.nix { };
          webcord = final.callPackage ./packages/webcord-release.nix { };
          rex = final.callPackage ./packages/rex.nix { };
        })
      ];
      linuxPkgs = import nixpkgs {
        system = "x86_64-linux";
        config.allowUnfree = true;
        inherit overlays;
      };
      archServerPkgs = linuxPkgs.extend (final: prev: {
        # Backport nixpkgs 611f667e just for QuanArch until the shared pin catches up.
        nodejs-slim = prev.nodejs-slim.overrideAttrs (attrs: old: {
          version = "26.15.1";
          src = final.fetchurl {
            url = "https://nodejs.org/dist/v${attrs.version}/node-v${attrs.version}.tar.xz";
            hash = "sha256-2MVkA//vtlQDNVQesDJho7sQetpvT1eYs5iQ81VW4fc=";
          };
          # Node 26.15.1 includes the histogram fix that nixpkgs patched into 26.15.0.
          patches = builtins.filter
            (patch: !(builtins.isAttrs patch && (patch.outputHash or null) == "sha256-9mDytOz3MLHr/yUMmGELN6lp4PWrq5KqpfjyYejYjBQ="))
            old.patches;
          meta = old.meta // {
            changelog = "https://nodejs.org/en/blog/release/v${attrs.version}";
          };
          passthru = old.passthru // {
            tests = old.passthru.tests // {
              version = final.testers.testVersion {
                package = attrs.finalPackage;
                version = "v${attrs.version}";
              };
            };
          };
        });
        nodejs = prev.nodejs.override { inherit (final) nodejs-slim; };
        # Keep the shared Pi pins intact; validate this server's runtime separately.
        pi-extensions = final.callPackage ./packages/pi-extensions.nix { nodeVersion = "26.15.1"; };
      });
      darwinPkgs = import nixpkgs {
        system = "aarch64-darwin";
        config.allowUnfree = true;
        inherit overlays;
      };
      devShell = pkgs: { bashCI ? false }: (if bashCI then pkgs.mkShellNoCC else pkgs.mkShell) {
        LAZY_NVIM_PATH = "${pkgs.vimPlugins.lazy-nvim}";
        packages = with pkgs; [
          coreutils
          gh
          git
          jq
          jujutsu
          neovim
          nodejs
          (python3.withPackages (packages: [ packages.pyyaml ]))
          rclone
          shellcheck
          tree-sitter
          tmux
          unzip
          zsh
        ] ++ lib.optional (!bashCI) pi-agent;
      };
      ciShell = pkgs: pkgs.mkShellNoCC {
        LAZY_NVIM_PATH = "${pkgs.vimPlugins.lazy-nvim}";
        packages = with pkgs; [
          git
          jq
          jujutsu
          neovim
          python3
          tree-sitter
          tmux
        ];
      };
    in
    {
      # Checks select this lock-pinned client without replacing a host runtime.
      packages.x86_64-linux.check-nix = linuxPkgs.nixVersions.latest;
      packages.aarch64-darwin.check-nix = darwinPkgs.nixVersions.latest;

      packages.x86_64-linux.obsidian-headless = linuxPkgs.obsidian-headless;
      packages.x86_64-linux.rex = rex-linux.packages.x86_64-linux.rex;
      packages.x86_64-linux.nodejs = linuxPkgs.nodejs;
      # Host-native Arch tools: retain the system Python and Bubblewrap paths.
      packages.x86_64-linux.agent-tools = linuxPkgs.runCommand "quanarch-agent-tools" {
        dontFixup = true;
      } ''
        install -Dm755 ${./config/arch-server/agent-gate} "$out/bin/agent-gate"
        install -Dm755 ${./config/arch-server/agent-review} "$out/bin/agent-review"
        install -Dm755 ${./config/arch-server/agent-flow} "$out/bin/agent-flow"
        install -Dm644 ${./config/arch-server/pi-verify.js} "$out/share/pi-verify/index.js"
        install -Dm755 ${./config/arch-server/agent-health} "$out/bin/agent-health"
        substituteInPlace "$out/bin/agent-health" --replace-fail '@yaml_site@' '${linuxPkgs.python3Packages.pyyaml}/${linuxPkgs.python3.sitePackages}'
        install -Dm644 ${./config/arch-server/quanarch-verify/plugin.yaml} "$out/share/quanarch-verify/plugin.yaml"
        install -Dm644 ${./config/arch-server/quanarch-verify/__init__.py} "$out/share/quanarch-verify/__init__.py"
        install -Dm755 ${./config/arch-server/agent-pre-commit} "$out/share/agent-tools/pre-commit"
        install -Dm755 ${./config/arch-server/agent-pre-push} "$out/share/agent-tools/q0-pre-push"
      '';
      packages.x86_64-linux.pi-agent = linuxPkgs.pi-agent;
      packages.x86_64-linux.pi-extensions = linuxPkgs.pi-extensions;
      packages.x86_64-linux.prefetch-npm-deps = linuxPkgs.prefetch-npm-deps;
      packages.x86_64-linux.ci-windows-bash-tools = linuxPkgs.symlinkJoin {
        name = "dotfiles-ci-windows-bash-tools";
        paths = with linuxPkgs; [
          jq
          jujutsu
          (python3.withPackages (packages: [ packages.pyyaml ]))
        ];
      };
      packages.aarch64-darwin.ci-portability-tools = darwinPkgs.symlinkJoin {
        name = "dotfiles-ci-portability-tools";
        paths = with darwinPkgs; [
          bash
          coreutils
          gnused
          neovim
          tmux
        ];
      };
      packages.aarch64-darwin.pi-extensions = darwinPkgs.pi-extensions;
      packages.aarch64-darwin.rex = darwinPkgs.rex;
      packages.aarch64-darwin.nodejs = darwinPkgs.nodejs;
      packages.aarch64-darwin.prefetch-npm-deps = darwinPkgs.prefetch-npm-deps;

      nixosConfigurations."${machine.hostName}" = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          { nixpkgs.overlays = overlays; }
          ./config/nixos/configuration.nix
          home-manager.nixosModules.home-manager
          { home-manager.sharedModules = [ rex-linux.homeManagerModules.default ./config/rex-linux.nix ]; }
        ];
      };

      nixosConfigurations."${machine.hostName}-wsl" = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          { nixpkgs.overlays = overlays; }
          nixos-wsl.nixosModules.default
          ./config/nixos-wsl/configuration.nix
          home-manager.nixosModules.home-manager
          { home-manager.sharedModules = [ rex-linux.homeManagerModules.default ./config/rex-linux.nix ]; }
        ];
      };

      darwinConfigurations.mac = nix-darwin.lib.darwinSystem {
        system = "aarch64-darwin";
        modules = [
          { nixpkgs.overlays = overlays; }
          ./config/darwin.nix
          home-manager.darwinModules.home-manager
        ];
      };

      homeConfigurations."${machine.username}@linux" = home-manager.lib.homeManagerConfiguration {
        pkgs = linuxPkgs;
        modules = [ ./config/home.nix rex-linux.homeManagerModules.default ./config/rex-linux.nix ];
      };

      homeConfigurations."${machine.username}@omarchy" = home-manager.lib.homeManagerConfiguration {
        pkgs = linuxPkgs;
        extraSpecialArgs.omarchy = true;
        modules = [ ./config/home.nix rex-linux.homeManagerModules.default ./config/rex-linux.nix ];
      };

      homeConfigurations."${machine.username}@arch-server" = home-manager.lib.homeManagerConfiguration {
        pkgs = archServerPkgs;
        extraSpecialArgs = {
          obsidianSync = true;
          googleDriveSync = true;
          storageOffsiteBackup = true;
          systemCompiler = true;
        };
        modules = [
          ./config/home.nix rex-linux.homeManagerModules.default ./config/rex-linux.nix
          ./config/qbittorrent-retention.nix
          {
            # Keep this security update scoped to the Arch server role.
            programs.git.package = linuxPkgs.git.overrideAttrs (final: previous: {
              version = "2.56.1";
              src = linuxPkgs.fetchurl {
                url = "https://www.kernel.org/pub/software/scm/git/git-2.56.1.tar.xz";
                hash = "sha256-8LC/iSZLm9LhxkA2PnUpZDmJ2nYoFgBHPFB0XNNKYH8=";
              };
              meta = previous.meta // {
                changelog = "https://github.com/git/git/blob/v${final.version}/Documentation/RelNotes/${final.version}.adoc";
              };
            });
            # The Windows GUI beta needs private HTTPS; other Linux profiles stay socket-only.
            services.rex.tailscale = {
              enable = true;
              hostname = "rex-quanarch";
              allowTailnetMembers = false;
            };
          }
        ];
      };

      apps.x86_64-linux.home-manager = {
        type = "app";
        program = "${home-manager.packages.x86_64-linux.home-manager}/bin/home-manager";
      };

      apps.aarch64-darwin.darwin-rebuild = {
        type = "app";
        program = "${nix-darwin.packages.aarch64-darwin.darwin-rebuild}/bin/darwin-rebuild";
      };

      devShells.x86_64-linux.default = devShell linuxPkgs { };
      devShells.x86_64-linux.bash-ci = devShell linuxPkgs { bashCI = true; };
      devShells.x86_64-linux.ci = ciShell linuxPkgs;
      devShells.aarch64-darwin.default = devShell darwinPkgs { };
      devShells.aarch64-darwin.ci = ciShell darwinPkgs;
    };
}
