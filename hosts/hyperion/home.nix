{ config, ... }:
{
  # Portal 2 Natif (`pkgs.source-recomp.portal2`) reads Portal 2's data from
  # Highball's Windows Steam, found at launch. Only this path is here: the app
  # itself is built from Valve's files and must stay out of anything CI
  # builds, which it pushes to a public cache
  home.file."Library/Application Support/Portal 2 Natif/game-dir".text =
    "${config.home.homeDirectory}/Library/Application Support/Highball/bottles/Games/drive_c/Program Files (x86)/Steam/steamapps/common/Portal 2";
}
