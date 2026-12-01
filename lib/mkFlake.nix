options:

let
  # Prepare often used variables
  inherit (options) root;
  inherit (options) inputs;
  inherit (inputs) self nixpkgs;
  lib = nixpkgs.lib;

  inputsHasHomeManager = hasAttr "home-manager" inputs;
  home-manager = inputs.home-manager or { };

  # Make required modules available
  inherit (builtins)
    pathExists
    readDir
    attrNames
    attrValues
    foldl'
    hasAttr
    elem
    ;

  inherit (lib)
    optional
    optionals
    genAttrs
    optionalAttrs
    recursiveUpdate
    mapAttrsToList
    flatten
    mkIf
    ;
  inherit (lib.fileset) toList fileFilter;

  # Default paths for systems, homeModules, nixosModules and overlays
  systemsPath = root + "/systems";
  nixosModulesPath = root + "/modules/nixos";
  homeModulesPath = root + "/modules/home";
  overlaysPath = root + "/overlays";
  packagesPath = root + "/packages";
  homesPath = root + "/homes";

  # supported systems
  supportedSystems =
    if hasAttr "supportedSystems" options then
      options.supportedSystems
    else
      [
        "x86_64-linux"
        "aarch64-darwin"
        "aarch64-linux"
      ];

  # Additional modules for each system
  allSystems = if (hasAttr "allSystems" options) then options.allSystems else { };

  # This helper function loads the dirs and subdirs
  # of a directory and creates a home attribute set
  # e.g.:    <root>/home/alice/default.nix
  # becomes:
  # alice = <root>/home/alice;
  dirToHomes =
    dir: stateVersion:
    let
      users = attrNames (readDir dir);
      homes = map (user: {
        "${user}" = {
          imports = [ (dir + "/${user}") ];
          home = {
            inherit stateVersion;
          };
        };
      }) users;
    in
    foldl' (setOfHomes: home: setOfHomes // home) { } homes;

  # This helper function loads the dirs and subdirs
  # of a directory and creates a hosts attribute set
  # e.g.:    <root>/systems/x86_64-linux/example/default.nix
  # becomes:
  # example = {
  #   system = "x86_64-linux";
  #   imports = [ <root>/systems/x86_64-linux/example ];
  # }
  dirToSystems =
    dir:
    let
      systemTypes = attrNames (readDir dir);
      systems = map (
        systemType:
        # End the evaluation if a system type is not in the supportedSystems list
        assert
          (elem systemType supportedSystems)
          || abort ''
            ${systemType} is not in the list of supported systems (${toString supportedSystems}).
            Please change the name of the directory or add the type to `supportedSystems`.
          '';
        (genAttrs (attrNames (readDir (dir + "/${systemType}"))) (
          system:
          let
            hasSystem = hasAttr "${system}" options;
            systemOptions = if hasSystem then options."${system}" else { };
          in
          lib.nixosSystem {
            system = systemType;
            specialArgs = {
              inherit inputs;
              inherit self;
            }
            // optionalAttrs (hasAttr "specialArgs" allSystems) allSystems.specialArgs
            // optionalAttrs (hasAttr "specialArgs" systemOptions) systemOptions.specialArgs;
            modules =
              let
                # Add own packages as overaly under pkgs.snowball.<package_name>
                snowballPackages =
                  if (pathExists packagesPath) then
                    {
                      snowballPackages = _final: _prev: {
                        snowball = self.packages."${systemType}";
                      };
                    }
                  else
                    { };
                # Combine package overlay with user defined overlays
                overlays =
                  if (pathExists overlaysPath) then
                    mapAttrsToList (name: value: value) (self.overlays // snowballPackages)
                  else
                    [ ];
              in
              [
                (dir + "/${systemType}/${system}")
                (_: {
                  nixpkgs = {
                    inherit overlays;
                    inherit (options.nixpkgs) config;
                  };
                })
              ]
              ++ optionals (hasAttr "modules" allSystems) allSystems.modules
              ++ optionals (hasAttr "modules" systemOptions) systemOptions.modules
              ++ optionals (pathExists nixosModulesPath) (flatten (attrValues self.nixosModules))
              ++ optionals inputsHasHomeManager [
                home-manager.nixosModules.home-manager
                (
                  { config, ... }:
                  {
                    home-manager = {
                      extraSpecialArgs = {
                        inherit inputs;
                        nixosConfig = config;
                        target = "${systemType}/${system}";
                      };
                      users = mkIf (pathExists homesPath) (dirToHomes homesPath config.system.stateVersion);
                    };
                  }
                )
              ];
          }
        ))
      ) systemTypes;
    in
    foldl' (setOfSystems: system: setOfSystems // system) { } systems;

  # This helper function loads the dirs and all its
  # subdirs of a directory and creates a module attribute set
  # e.g.:    <root>/modules/example/test/default.nix
  # becomes:
  # example = [ <root>/modules/example/test/default.nix ];
  dirToModules =
    dir:
    let
      modules = attrNames (readDir dir);
      modulesWithSubmodules = map (module: {
        "${module}" = toList ((fileFilter (file: file.name == "default.nix")) (dir + "/${module}"));
      }) modules;
    in
    foldl' (setOfModules: module: setOfModules // module) { } modulesWithSubmodules;

  # This helper function loads the dirs and all its
  # subdirs of a directory and creates a overlay attribute set
  # e.g.:    <root>/overlays/example/default.nix
  # becomes:
  # example = <<lambda @ <root>/overlays/example/default.nix:3:1>>;
  dirToOverlays =
    dir:
    let
      overlayNames = attrNames (readDir dir);
      overlays = map (overlay: {
        "${overlay}" = import (dir + "/${overlay}") {
          inherit inputs;
          inherit self;
        };
      }) overlayNames;
    in
    foldl' (setOfOverlays: overlay: setOfOverlays // overlay) { } overlays;

  # This helper function loads the dirs and all its
  # subdirs of a directory and creates a attribute set
  # of packages for each system in supportedSystems
  # e.g.:    <root>/packages/example/default.nix
  # becomes:
  # {
  #   x86_64-linux.example = pkgs.callPackage <root>/packages/example/default.nix {};
  #   aarch64-linux.example = pkgs.callPackage <root>/packages/example/default.nix {};
  #   aarch64-darwin.example = pkgs.callPackage <root>/packages/example/default.nix {};
  # };
  dirToPackages =
    dir:
    let
      packageNames = attrNames (readDir dir);
      packagesList = map (
        package:
        map (
          system:
          let
            pkgs = import nixpkgs { inherit system; };
          in
          {
            "${system}"."${package}" = pkgs.callPackage (dir + "/${package}") { };
          }
        ) supportedSystems
      ) packageNames;
      packages = lib.lists.flatten packagesList;
    in
    foldl' (setOfOverlays: overlay: recursiveUpdate setOfOverlays overlay) { } packages;
in
optionalAttrs (pathExists systemsPath) {
  nixosConfigurations = dirToSystems systemsPath;
}
// optionalAttrs (pathExists nixosModulesPath) {
  nixosModules = dirToModules nixosModulesPath;
}
// optionalAttrs (pathExists homeModulesPath) {
  homeModules = dirToModules homeModulesPath;
}
// optionalAttrs (pathExists overlaysPath) {
  overlays = dirToOverlays overlaysPath;
}
// optionalAttrs (pathExists packagesPath) {
  packages = dirToPackages packagesPath;
}
