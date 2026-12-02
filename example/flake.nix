{
  description = "Snowball lib test";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    snowball.url = "path:../";

    home-manager.url = "github:nix-community/home-manager";

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs:
    inputs.snowball.lib.mkFlake {
      inherit inputs;
      root = ./.;

      nixpkgs.config = {
        allowUnfree = true;
      };

      systems = {
        example.modules = with inputs; [ disko.nixosModules.disko ];
      };
    };
}
