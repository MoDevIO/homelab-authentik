{
  services.authentik.environmentFile = "/run/secrets/authentik.env";

  homelab.authentik = {
    enable = true;
    url = "https://auth.example.com";
    clientSecretsDir = "/run/secrets/authentik/clients";

    apps = {
      # forward auth via the embedded outpost, access for group "whoami-users"
      whoami = {
        type = "proxy";
        host = "https://whoami.example.com";
      };

      # OIDC, secret from /run/secrets/authentik/clients/immich
      immich = {
        type = "oidc";
        clientId = "immich";
        redirectUris = [
          "app.immich:///oauth-callback"
          "https://photos.example.com/auth/login"
        ];
        groups = [
          "immich-users"
          "family"
        ];
      };
    };

    brands."auth.example.com".title = "Example";
  };
}
