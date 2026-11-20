self: super: {
  utm =
    assert super.lib.versionOlder super.utm.version "5.0.9-2";
    super.utm.overrideAttrs (old: {
      # Fixes Windows VMs crashing on reboot or shutdown with the 3D graphics driver
      # https://github.com/utmapp/UTM/issues/7981
      version = "5.0.9-2";

      src = old.src.overrideAttrs {
        hash = "sha256-Gnbdz2GrQkpa4dG2ihapsuhLdIcWr86QXud3QNjoYSc=";
      };
    });
}
