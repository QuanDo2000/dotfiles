# One fresh, pure evaluation of the real flake for each profile test run.
{ flakeRef }:
let
  flake = builtins.getFlake flakeRef;
  machine = import (flake.outPath + "/config/host.nix");
  summarize = import ./profile-summary.nix;
  linux = flake.homeConfigurations."${machine.username}@linux".config;
  arch = flake.homeConfigurations."${machine.username}@arch-server".config;
  nixos = flake.nixosConfigurations.${machine.hostName}.config;
  nixosWsl = flake.nixosConfigurations."${machine.hostName}-wsl".config;
  darwin = flake.darwinConfigurations.mac.config;
in
{
  profiles = {
    linux = summarize linux;
    arch-server = summarize arch;
    omarchy = summarize flake.homeConfigurations."${machine.username}@omarchy".config;
    nixos = summarize nixos.home-manager.users.${machine.username};
    nixos-wsl = summarize nixosWsl.home-manager.users.${machine.username};
    darwin = summarize darwin.home-manager.users.${machine.username};
  };
  nixosWrappers = builtins.attrNames nixos.security.wrappers;
  storageGuard = arch.home.activation.checkStorageOffsiteLocalExcludes;
  homePackageContracts = import ./home-package-contracts.nix { inherit flake machine; };
  packageSources = {
    arch = flake.homeConfigurations."${machine.username}@arch-server".pkgs.pi-extensions.outPath;
    linux = flake.packages.x86_64-linux.pi-extensions.outPath;
    darwin = flake.packages.aarch64-darwin.pi-extensions.outPath;
  };
}
