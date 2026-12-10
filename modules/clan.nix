let
  shared =
    {
      options,
      hostname,
      lib,
      ...
    }:
    let
      publicKey = machine: generator: ../vars/per-machine/${machine}/${generator}/value;
      machines = builtins.attrNames (builtins.readDir ../vars/per-machine);
      knownHost = name: publicKeyFile: {
        inherit name;
        value = {
          hostNames = [ name ];
          inherit publicKeyFile;
        };
      };
      hostKeys = lib.concatMap (
        machine:
        let
          openssh = publicKey machine "openssh/ssh.id_ed25519.pub";
          initrd = publicKey machine "initrd-ssh/id_ed25519.pub";
        in
        lib.optional (builtins.pathExists openssh) (knownHost machine openssh)
        ++ lib.optional (builtins.pathExists initrd) (knownHost "${machine}-unlock" initrd)
      ) machines;
    in
    {
      config = lib.mkMerge [
        (lib.optionalAttrs (options ? clan) {
          clan.core.networking.targetHost = "root@${hostname}";
        })
        { programs.ssh.knownHosts = builtins.listToAttrs hostKeys; }
      ];
    };
in
{
  nixosModule = shared;

  darwinModule = shared;
}
