{
  description = "Declarative authentik applications for NixOS (homelab.authentik)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    authentik-nix.url = "github:nix-community/authentik-nix";
    authentik-nix.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    {
      self,
      nixpkgs,
      authentik-nix,
    }:
    let
      lib = import ./lib.nix { inherit (nixpkgs) lib; };
      system = "x86_64-linux";
    in
    {
      inherit lib;

      # authentik-nix + homelab.authentik
      nixosModules.default = {
        imports = [
          authentik-nix.nixosModules.default
          self.nixosModules.homelab-authentik
        ];
      };

      # only homelab.authentik, if you import authentik-nix yourself
      nixosModules.homelab-authentik = import ./module.nix { inherit lib; };

      # `nix build .#checks.x86_64-linux.blueprint && cat result`
      checks.${system}.blueprint =
        (nixpkgs.lib.nixosSystem {
          inherit system;
          modules = [
            self.nixosModules.default
            ./example.nix
            {
              boot.isContainer = true;
              system.stateVersion = "26.11";
            }
          ];
        }).config.homelab.authentik.blueprint;

      formatter.${system} = nixpkgs.legacyPackages.${system}.nixfmt-rfc-style;
    };
}
