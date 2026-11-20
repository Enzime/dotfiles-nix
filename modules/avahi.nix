{
  nixosModule = {
    services.avahi.enable = true;
    services.avahi.settings.publish.disable-publishing = false;
    services.avahi.settings.publish.disable-user-service-publishing = false;
    services.avahi.settings.publish.publish-addresses = true;
    services.avahi.nssmdns4 = true;
  };
}
