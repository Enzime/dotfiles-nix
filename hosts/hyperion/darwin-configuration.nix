{
  user,
  config,
  ...
}:

{
  networking.knownNetworkServices = [ "Wi-Fi" ];

  nix.registry.ln.to = {
    type = "git";
    url = "file://${config.users.users.${user}.home}/Code/nixpkgs";
  };
  nix.registry.lnd.to = {
    type = "git";
    url = "file://${config.users.users.${user}.home}/Code/nix-darwin";
  };

  system.defaults.dock.persistent-apps = [
    "/Applications/Firefox.app"
    "${config.users.users.${user}.home}/Applications/Home Manager Apps/Ghostty.app"
    "${config.users.users.${user}.home}/Applications/Home Manager Apps/Visual Studio Code.app"
    "${config.users.users.${user}.home}/Applications/Home Manager Apps/Spotify.app"
  ];

  system.stateVersion = 6;
}
