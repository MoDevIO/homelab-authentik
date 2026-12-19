# homelab-authentik

NixOS module that declares [authentik](https://goauthentik.io) applications
in Nix. Built on [authentik-nix](https://github.com/nix-community/authentik-nix).

`homelab.authentik.apps` is rendered into one authentik **blueprint** and
added next to the shipped blueprints (`blueprints_dir`). authentik applies it on
start and whenever it changes. Rebuild, and the app exists.

What it manages:

- applications + providers (`oidc` = OAuth2/OpenID, `proxy` = forward auth single app)
- access groups: each is created if missing and bound to its app (default `<name>-users`)
- the embedded outpost (all `proxy` apps are assigned to it)
- brands (title / logo / favicon per domain)

What it does **not** manage: users, group membership, flows, stages. Those stay
in the UI. Default flows are only referenced.

## Usage

```nix
# flake.nix
inputs.homelab-authentik.url = "github:MoDevIO/homelab-authentik";
inputs.homelab-authentik.inputs.nixpkgs.follows = "nixpkgs";

# nixos config
imports = [ inputs.homelab-authentik.nixosModules.default ]; # includes authentik-nix

services.authentik.environmentFile = "/run/secrets/authentik.env";

homelab.authentik = {
  enable = true;
  url = "https://auth.example.com";

  apps.whoami = {
    type = "proxy";
    host = "https://whoami.example.com";
  };

  clientSecretsDir = "/run/secrets/authentik/clients";

  apps.immich = {
    type = "oidc";
    clientId = "immich";
    redirectUris = [ "https://photos.example.com/auth/login" ];
  };
};
```

Already importing authentik-nix yourself? Use `nixosModules.homelab-authentik`.

### OIDC client secrets

These never go into the store. Point the module at files, for example sops secrets:

```nix
homelab.authentik.clientSecretsDir = "/run/secrets/authentik/clients"; # app foo -> .../foo
# or per app:
homelab.authentik.apps.foo.clientSecretFile = "/run/secrets/foo-oidc";
```

A small root oneshot unit (`homelab-authentik-secrets`) reads the files at boot and
writes them to an env file that the authentik units load. The blueprint then
reads them with `!Env AUTHENTIK_CLIENT_SECRET_<NAME>`. If you already have an
env file, set `clientSecretEnv` instead. With neither set, authentik generates
the secret. After rotating a secret, restart `homelab-authentik-secrets` and authentik.

### Inspect the output

```sh
nix build .#checks.x86_64-linux.blueprint && cat result   # example.nix
```
