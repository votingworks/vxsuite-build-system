{
  description = "Spike: Nix-built VxSuite trusted build images";

  inputs = {
    # Tracks the stable branch; flake.lock pins the exact commit. Bumping the
    # pin (`nix flake update nixpkgs`) is the equivalent of moving the apt
    # snapshot date.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    vxsuite = {
      url = "git+file:///home/brian/code/vxsuite?rev=bb49ccb3c5cd094e3ae1a96aa28091b9f3914bfc";
      flake = false;
    };
    vxsuite-complete-system = {
      url = "git+file:///home/brian/code/vxsuite-complete-system?rev=c4212718e53e4e446cea8f4a0600bea9d3ce2dcb";
      flake = false;
    };
    kiosk-browser = {
      url = "github:votingworks/kiosk-browser/3212a0f71a2e076ce791d4120a3985cf6339eb72";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      rust-overlay,
      vxsuite,
      kiosk-browser,
      vxsuite-complete-system,
    }:
    let
      system = "x86_64-linux";
      overlays = [
        rust-overlay.overlays.default
        (import ./overlay.nix { inherit vxsuite kiosk-browser vxsuite-complete-system; })
      ];
      pkgs = import nixpkgs { inherit system overlays; };

      mkMachine =
        modules:
        nixpkgs.lib.nixosSystem {
          modules = [
            { nixpkgs.hostPlatform = system; }
            { nixpkgs.overlays = overlays; }
            ./modules/appliance.nix
            {
              vx.codeVersion = "${builtins.substring 0 8 vxsuite.lastModifiedDate}-${builtins.substring 0 10 vxsuite.rev}";
            }
          ]
          ++ modules;
        };
    in
    {
      overlays.default = nixpkgs.lib.composeManyExtensions overlays;

      nixosConfigurations = {
        vxscan = mkMachine [ ./modules/vxscan.nix ];
        vxscan-qa = mkMachine [
          ./modules/vxscan.nix
          { vx.qa = true; }
        ];
      };

      packages.${system} = {
        inherit (pkgs.vx)
          nodejs
          pnpm
          rust
          pnpmDeps
          cargoVendor
          playwright-chromium-headless-shell
          vxscan
          electron
          kiosk-browser
          openssl-fips-provider
          ;
        image-vxscan = self.nixosConfigurations.vxscan.config.system.build.image;
        image-vxscan-qa = self.nixosConfigurations.vxscan-qa.config.system.build.image;
      };
    };
}
