# Declarative authentik: `homelab.authentik` -> one authentik blueprint.
#
# Applications (OIDC + forward-auth proxy), their access groups, the embedded
# outpost and brands are rendered into a blueprint that authentik applies on
# start (and whenever the file changes). Users and group *membership* are NOT
# managed here (UI as before); the blueprint only makes sure each access group
# exists and is bound to its app. Default flows / stages stay as shipped.
#
# Adding an app is usually just:
#
#   homelab.authentik.apps.foo = {
#     type = "proxy";
#     host = "https://foo.example.com";
#   };
#
# -> group "foo-users" is created and bound; add people to it in the UI.
{ lib }@flake:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkOption
    types
    filterAttrs
    mapAttrsToList
    concatMap
    concatStringsSep
    ;
  cfg = config.homelab.authentik;

  # ---------------------------------------------------------------------------
  # Tiny YAML emitter. JSON is valid YAML flow style, so everything is emitted
  # as JSON except tagged nodes (!KeyOf, !Find, !Env), which YAML allows in
  # front of any flow node.
  tag = t: value: {
    _yamlTag = t;
    inherit value;
  };
  keyOf = id: tag "!KeyOf" id;
  find =
    model: field: value:
    tag "!Find" [
      model
      [
        field
        value
      ]
    ];
  env = name: tag "!Env" name;

  toYAML =
    v:
    if lib.isAttrs v && v ? _yamlTag then
      "${v._yamlTag} ${toYAML v.value}"
    else if lib.isAttrs v then
      "{"
      + concatStringsSep ", " (
        mapAttrsToList (k: x: "${builtins.toJSON k}: ${toYAML x}") (filterAttrs (_: x: x != null) v)
      )
      + "}"
    else if lib.isList v then
      "[" + concatStringsSep ", " (map toYAML v) + "]"
    else
      builtins.toJSON v;

  # ---------------------------------------------------------------------------
  # References to objects authentik ships by default.
  flow = slug: find "authentik_flows.flow" "slug" slug;
  scope = s: find "authentik_providers_oauth2.scopemapping" "managed" "goauthentik.io/providers/${s}";
  certByName = name: find "authentik_crypto.certificatekeypair" "name" name;

  oidcApps = filterAttrs (_: a: a.type == "oidc") cfg.apps;
  proxyApps = filterAttrs (_: a: a.type == "proxy") cfg.apps;
  secretApps = filterAttrs (_: a: a.type == "oidc" && a.clientSecretEnv != null) cfg.apps;

  allGroups = lib.unique (concatMap (a: a.groups) (lib.attrValues cfg.apps));

  # ---------------------------------------------------------------------------
  # Blueprint entries
  entry = model: id: identifiers: attrs: {
    inherit
      model
      id
      identifiers
      attrs
      ;
    state = "present";
  };

  # Make sure the shipped flows / scope mappings exist before we reference them.
  dependencies =
    map
      (name: {
        model = "authentik_blueprints.metaapplyblueprint";
        attrs = {
          identifiers = { inherit name; };
          required = true;
        };
      })
      [
        "Default - Provider authorization flow (implicit consent)"
        "Default - Provider authorization flow (explicit consent)"
        "Default - Provider invalidation flow"
        "System - OAuth2 Provider - Scopes"
        "System - Proxy Provider - Scopes"
      ];

  # Only ensures the group exists; no attrs, so membership is left alone.
  groupEntries = map (
    name: entry "authentik_core.group" "group-${name}" { inherit name; } { }
  ) allGroups;

  providerCommon = name: a: {
    name = "Provider for ${a.slug}";
    authorization_flow = flow (
      if a.consent then
        "default-provider-authorization-explicit-consent"
      else
        "default-provider-authorization-implicit-consent"
    );
    invalidation_flow = flow "default-provider-invalidation-flow";
    access_token_validity = a.accessTokenValidity;
  };

  oidcProviderEntries = mapAttrsToList (
    name: a:
    entry "authentik_providers_oauth2.oauth2provider" "provider-${name}"
      { name = "Provider for ${a.slug}"; }
      (
        providerCommon name a
        // {
          client_type = "confidential";
          client_id = a.clientId;
          client_secret = if a.clientSecretEnv != null then env a.clientSecretEnv else null;
          redirect_uris = map (url: {
            matching_mode = "strict";
            inherit url;
          }) a.redirectUris;
          logout_uri = a.logoutUri;
          logout_method = "backchannel";
          signing_key = certByName cfg.signingKey;
          sub_mode = "hashed_user_id";
          include_claims_in_id_token = true;
          refresh_token_threshold = "hours=1";
          grant_types = a.grantTypes;
          property_mappings = map (s: scope "oauth2/scope-${s}") a.scopes;
        }
      )
  ) oidcApps;

  proxyProviderEntries = mapAttrsToList (
    name: a:
    entry "authentik_providers_proxy.proxyprovider" "provider-${name}"
      { name = "Provider for ${a.slug}"; }
      (
        providerCommon name a
        // {
          mode = "forward_single";
          external_host = a.host;
          intercept_header_auth = true;
          property_mappings = map (s: scope "oauth2/scope-${s}") a.scopes ++ [ (scope "proxy/scope-proxy") ];
        }
      )
  ) proxyApps;

  appEntries = mapAttrsToList (
    name: a:
    entry "authentik_core.application" "app-${name}" { inherit (a) slug; } {
      name = a.displayName;
      provider = keyOf "provider-${name}";
      meta_launch_url = a.launchUrl;
      meta_icon = a.icon;
      group = a.section;
      open_in_new_tab = a.openInNewTab;
      policy_engine_mode = "any";
    }
  ) cfg.apps;

  bindingEntries = concatMap (
    name:
    lib.imap0 (
      i: g:
      entry "authentik_policies.policybinding" null
        {
          target = keyOf "app-${name}";
          group = keyOf "group-${g}";
        }
        {
          order = i;
          enabled = true;
          negate = false;
        }
    ) cfg.apps.${name}.groups
  ) (lib.attrNames cfg.apps);

  outpostEntry =
    entry "authentik_outposts.outpost" "embedded-outpost"
      { managed = "goauthentik.io/outposts/embedded"; }
      {
        name = "authentik Embedded Outpost";
        type = "proxy";
        providers = map (n: keyOf "provider-${n}") (lib.attrNames proxyApps);
        config = {
          authentik_host = cfg.url;
          authentik_host_browser = cfg.url;
          authentik_host_insecure = false;
          log_level = "info";
        };
      };

  brandEntries = mapAttrsToList (
    domain: b:
    entry "authentik_brands.brand" null { inherit domain; } {
      branding_title = b.title;
      branding_logo = b.logo;
      branding_favicon = b.favicon;
    }
  ) cfg.brands;

  entries =
    dependencies
    ++ groupEntries
    ++ oidcProviderEntries
    ++ proxyProviderEntries
    ++ appEntries
    ++ bindingEntries
    ++ [ outpostEntry ]
    ++ brandEntries;

  blueprint = pkgs.writeText "homelab-authentik.yaml" ''
    # yaml-language-server: $schema=https://goauthentik.io/blueprints/schema.json
    # Generated from homelab.authentik. Do not edit.
    version: 1
    metadata:
      name: homelab.authentik (nix)
      labels:
        blueprints.goauthentik.io/description: Generated by NixOS
    entries:
    ${concatStringsSep "\n" (map (e: "  - ${toYAML e}") entries)}
  '';

  # ---------------------------------------------------------------------------
  appModule =
    { name, config, ... }:
    {
      options = {
        type = mkOption {
          type = types.enum [
            "oidc"
            "proxy"
          ];
          description = "oidc: OAuth2/OpenID provider. proxy: forward auth (single application) via the embedded outpost.";
        };
        slug = mkOption {
          type = types.str;
          default = name;
          description = "Application slug (part of the OIDC issuer URL: /application/o/<slug>/).";
        };
        displayName = mkOption {
          type = types.str;
          default = config.slug;
        };
        groups = mkOption {
          type = types.listOf types.str;
          default = [ "${name}-users" ];
          description = ''
            Groups allowed to use the app (created if missing, membership managed in
            the UI). [ ] = no access policy, every user may use it.
          '';
        };
        scopes = mkOption {
          type = types.listOf types.str;
          default =
            if config.type == "proxy" then
              [
                "openid"
                "email"
                "profile"
                "entitlements"
              ]
            else
              [
                "openid"
                "email"
                "profile"
              ];
          description = "Managed OAuth scope mappings (goauthentik.io/providers/oauth2/scope-<name>).";
        };
        consent = mkOption {
          type = types.bool;
          default = false;
          description = "Use the explicit consent authorization flow.";
        };
        accessTokenValidity = mkOption {
          type = types.str;
          default = if config.type == "oidc" then "minutes=5" else "hours=24";
        };
        grantTypes = mkOption {
          type = types.listOf (
            types.enum [
              "authorization_code"
              "implicit"
              "hybrid"
              "refresh_token"
              "client_credentials"
              "password"
              "urn:ietf:params:oauth:grant-type:device_code"
              "urn:ietf:params:oauth:grant-type:token-exchange"
            ]
          );
          default = [
            "authorization_code"
            "refresh_token"
          ];
          description = ''
            Allowed OAuth grant types (oidc apps). Must be set explicitly: providers
            created by a blueprint get none, and every login fails with
            "Invalid grant_type for provider".
          '';
        };

        # proxy
        host = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "External URL of a proxy app, e.g. https://app.example.com";
        };

        # oidc
        clientId = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = "OIDC client id. null lets authentik generate one.";
        };
        clientSecretFile = mkOption {
          type = types.nullOr types.str;
          default =
            if config.type == "oidc" && cfg.clientSecretsDir != null then
              "${cfg.clientSecretsDir}/${name}"
            else
              null;
          defaultText = lib.literalExpression ''"''${clientSecretsDir}/<name>"'';
          description = ''
            File with the client secret (e.g. a sops secret). Read as root at start,
            never copied to the store.
          '';
        };
        clientSecretEnv = mkOption {
          type = types.nullOr types.str;
          default = if config.clientSecretFile != null then flake.lib.clientSecretEnv name else null;
          defaultText = lib.literalExpression ''"AUTHENTIK_CLIENT_SECRET_<NAME>" if clientSecretFile is set'';
          description = ''
            Env var holding the client secret. Filled from `clientSecretFile`, or provide
            it yourself in services.authentik.environmentFile. null = authentik generates one.
          '';
        };
        redirectUris = mkOption {
          type = types.listOf types.str;
          default = [ ];
        };
        logoutUri = mkOption {
          type = types.str;
          default = "";
        };

        # presentation
        launchUrl = mkOption {
          type = types.str;
          default = if config.host != null then config.host else "";
        };
        icon = mkOption {
          type = types.str;
          default = "";
        };
        section = mkOption {
          type = types.str;
          default = "";
          description = "Group/section the app is shown under in the user library.";
        };
        openInNewTab = mkOption {
          type = types.bool;
          default = false;
        };
      };
    };
in
{
  options.homelab.authentik = {
    enable = lib.mkEnableOption "authentik with nix-declared applications";

    clientSecretsDir = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "/run/secrets/authentik/clients";
      description = "Default for every OIDC app: clientSecretFile = <dir>/<app name>.";
    };

    url = mkOption {
      type = types.str;
      example = "https://auth.example.com";
      description = "Public URL of authentik (used by the embedded outpost).";
    };

    signingKey = mkOption {
      type = types.str;
      default = "authentik Self-signed Certificate";
      description = "Name of the certificate used to sign OIDC tokens.";
    };

    apps = mkOption {
      default = { };
      type = types.attrsOf (types.submodule appModule);
    };

    brands = mkOption {
      default = { };
      type = types.attrsOf (
        types.submodule {
          options = {
            title = mkOption {
              type = types.str;
              default = "authentik";
            };
            logo = mkOption {
              type = types.str;
              default = "/static/dist/assets/icons/icon_left_brand.svg";
            };
            favicon = mkOption {
              type = types.str;
              default = "/static/dist/assets/icons/icon.png";
            };
          };
        }
      );
    };

    # outputs -----------------------------------------------------------------
    blueprint = mkOption {
      type = types.package;
      readOnly = true;
      default = blueprint;
      description = "The generated blueprint file.";
    };

    clientSecretEnvs = mkOption {
      type = types.attrsOf types.str;
      readOnly = true;
      default = lib.mapAttrs (_: a: a.clientSecretEnv) secretApps;
      description = "app name -> env var the environmentFile must provide.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.authentik = {
      enable = true;
      # Shipped blueprints + ours, so the defaults keep being applied.
      # Real files, no symlinks: authentik resolves each path and refuses
      # anything outside blueprints_dir ("Invalid blueprint path").
      settings.blueprints_dir = "${pkgs.runCommand "authentik-blueprints" { } ''
        cp -rL --no-preserve=mode ${config.services.authentik.authentikComponents.staticWorkdirDeps}/blueprints $out
        mkdir -p $out/homelab
        cp ${blueprint} $out/homelab/authentik.yaml
      ''}";
    };

    # Turn clientSecretFile's into an env file authentik (DynamicUser) can use.
    systemd.services =
      let
        files = filterAttrs (_: a: a.clientSecretFile != null && a.clientSecretEnv != null) cfg.apps;
        envFile = "/run/homelab-authentik/client-secrets.env";
        units = [
          "authentik-migrate"
          "authentik-worker"
          "authentik"
        ];
      in
      lib.mkIf (files != { }) (
        {
          homelab-authentik-secrets = {
            description = "Collect authentik OIDC client secrets";
            before = map (u: "${u}.service") units;
            requiredBy = map (u: "${u}.service") units;
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              RuntimeDirectory = "homelab-authentik";
              RuntimeDirectoryMode = "0700";
              UMask = "0077";
            };
            script = ''
              {
              ${concatStringsSep "\n" (
                mapAttrsToList (
                  _: a: ''printf '%s=%s\n' ${a.clientSecretEnv} "$(cat ${lib.escapeShellArg a.clientSecretFile})"''
                ) files
              )}
              } > ${envFile}.tmp
              mv ${envFile}.tmp ${envFile}
            '';
          };
        }
        // lib.genAttrs units (_: {
          serviceConfig.EnvironmentFile = [ envFile ];
        })
      );

    assertions =
      mapAttrsToList (n: a: {
        assertion = a.type != "proxy" || a.host != null;
        message = "homelab.authentik.apps.${n}: proxy apps need `host`.";
      }) cfg.apps
      ++ mapAttrsToList (n: a: {
        assertion = a.type != "oidc" || a.redirectUris != [ ];
        message = "homelab.authentik.apps.${n}: oidc apps need `redirectUris`.";
      }) cfg.apps;
  };
}
