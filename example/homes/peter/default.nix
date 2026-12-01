{ nixosConfig, ... }:

{
  home = {
    inherit (nixosConfig.system) stateVersion;
  };
}
