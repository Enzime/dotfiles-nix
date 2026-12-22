{ hostname, ... }:
{
  imports = [
    (import ../../modules/terranix/restic.nix {
      inherit hostname;
      name = "restic";
    })
  ];
}
