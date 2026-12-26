{
  darwinModule = {
    programs.mas.packages.Amphetamine = 937984704;

    launchd.user.agents.amphetamine = {
      command = ''"/Applications/Amphetamine.app/Contents/MacOS/Amphetamine"'';
      serviceConfig.RunAtLoad = true;
    };
  };
}
