{ lib }:
{
  # Env var the blueprint reads an OIDC app's client secret from.
  # Put `<this>=<secret>` into services.authentik.environmentFile.
  clientSecretEnv =
    name: "AUTHENTIK_CLIENT_SECRET_${lib.toUpper (lib.replaceStrings [ "-" ] [ "_" ] name)}";
}
