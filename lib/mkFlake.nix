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
    listToAttrs
    hasAttr
    elem
    ;

  inherit (lib)
    optionals
    optionalAttrs
    mapAttrsToList
    flatten
    filterAttrs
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
  systemsOptions = options.systems or { };
  allSystemsOptions = systemsOptions.all or { };
  homesOptions = options.homes or { };
  allHomesOptions = homesOptions.all or { };

  # This helper function checks if a subdir is a directory and returns its name if so
  getSupDirs = dir: attrNames (filterAttrs (_: type: type == "directory") (readDir dir));

  # This helper function loads the dirs and subdirs
  # of a directory and creates a home attribute set
  # e.g.:    <root>/home/alice/default.nix
  # becomes:
  # alice = <root>/home/alice;
  dirToHomes =
    dir: nixosConfig:
    let
      users = attrNames (readDir dir);
      homesList = map (
        user:
        let
          homeOptions = homesOptions."${user}".modules or [ ];
        in
        {
          name = user;
          value = {
            imports = [ (dir + "/${user}") ] ++ homeOptions;
            home = {
              inherit (nixosConfig.system) stateVersion;
              homeDirectory = lib.mkDefault (nixosConfig.users.users."${user}".home or "");
            };
          };
        }
      ) users;
    in
    listToAttrs homesList;

  # This helper function loads the dirs and subdirs
  # of a directory and creates a hosts attribute se(t
  # e.g.:    <root>/systems/x86_64-linux/example/default.nix
  # becomes:
  # example = {
  #   system = "x86_64-linux";
  #   imports = [ <root>/systems/x86_64-linux/example ];
  # }
  dirToSystems =
    dir:
    let
      systemTypes = getSupDirs dir;
      systemsList = map (
        systemType:
        # End the evaluation if a system type is not in the supportedSystems list
        assert
          (elem systemType supportedSystems)
          || abort ''
            ${systemType} is not in the list of supported systems (${toString supportedSystems}).
            Please change the name of the directory or add the type to `supportedSystems`.
          '';

        let
          systemNames = getSupDirs (dir + "/${systemType}");
        in
        map (
          name:
          let
            systemOptions = systemsOptions."${name}" or { };
          in
          {
            inherit name;
            value = lib.nixosSystem {
              system = systemType;

              specialArgs = {
                inherit inputs;
                inherit self;
              }
              // (systemOptions.specialArgs or { })
              // (allSystemsOptions.specialArgs or { });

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
                  overlays = mapAttrsToList (name: value: value) (
                    snowballPackages // optionalAttrs (pathExists overlaysPath) self.overlays
                  );
                in
                [
                  (dir + "/${systemType}/${name}")
                  (_: {
                    nixpkgs = {
                      inherit overlays;
                      inherit (options.nixpkgs) config;
                    };

                    networking.hostName = lib.mkDefault name;
                  })
                ]
                ++ (allSystemsOptions.modules or [ ])
                ++ (systemOptions.modules or [ ])
                ++ optionals (pathExists nixosModulesPath) (flatten (attrValues self.nixosModules))
                ++ optionals inputsHasHomeManager [
                  home-manager.nixosModules.home-manager
                  (
                    { config, ... }:
                    let
                      validUsers = attrNames config.users.users;
                      homes = if (pathExists homesPath) then (dirToHomes homesPath config) else { };
                      validHomes = filterAttrs (name: value: (elem name validUsers)) homes;
                    in
                    {
                      home-manager = {
                        extraSpecialArgs = {
                          inherit inputs;
                          nixosConfig = config;
                          target = "${systemType}/${name}";
                        };
                        sharedModules = allHomesOptions.modules or [ ];
                        users = validHomes;
                      };
                    }
                  )
                ];
            };
          }
        ) systemNames
      ) systemTypes;
    in
    listToAttrs (flatten systemsList);

  # This helper function loads the dirs and all its
  # subdirs of a directory and creates a module attribute set
  # e.g.:    <root>/modules/example/test/default.nix
  # becomes:
  # example = [ <root>/modules/example/test/default.nix ];
  dirToModules =
    dir:
    let
      modules = getSupDirs dir;
      modulesList = map (module: {
        name = module;
        value = toList ((fileFilter (file: file.name == "default.nix")) (dir + "/${module}"));
      }) modules;
    in
    listToAttrs modulesList;

  # This helper function loads the dirs and all its
  # subdirs of a directory and creates a overlay attribute set
  # e.g.:    <root>/overlays/example/default.nix
  # becomes:
  # example = <<lambda @ <root>/overlays/example/default.nix:3:1>>;
  dirToOverlays =
    dir:
    let
      overlayNames = getSupDirs dir;
      overlaysList = map (overlay: {
        name = overlay;
        value = import (dir + "/${overlay}") {
          inherit inputs;
          inherit self;
        };
      }) overlayNames;
    in
    listToAttrs overlaysList;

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
      packageNames = getSupDirs dir;
      packagesList = map (system: {
        name = system;
        value = listToAttrs (
          map (
            package:
            let
              pkgs = import nixpkgs { inherit system; };
            in
            {
              name = package;
              value = pkgs.callPackage (dir + "/${package}") { };
            }
          ) packageNames
        );
      }) supportedSystems;
    in
    listToAttrs packagesList;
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
