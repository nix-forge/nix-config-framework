{
  inputs,
  lib,
  config,
  withSystem,
  self,
  flake-parts-lib,
  ...
}@flakeArgs:
let
  inherit (builtins) attrNames;
  inherit (lib) mkOption types;
  frameworkLib = import ./lib { inherit lib; };
  cfg = config.nixConfigFramework;
  inherit (cfg) root;
  moduleArgs = flakeArgs // {
    inherit root;
  };
  publish =
    if cfg.publishedModuleArgs == { } then
      lib.id
    else
      frameworkLib.publishModule {
        scope = root + "/modules";
        args = cfg.publishedModuleArgs;
      };
  modulesFor =
    localClass: sharedClass:
    lib.mapAttrs (_: publish) (
      frameworkLib.disjoint (frameworkLib.mkModuleSet (root + "/modules/${localClass}")) (
        frameworkLib.mkSharedModuleSet {
          args = moduleArgs;
          class = sharedClass;
          root = root + "/modules/shared";
        }
      )
    );
  inherit (config.flake) darwinModules homeModules nixosModules;
  moduleCatalog = {
    nixos = nixosModules;
    homeManager = homeModules;
    darwin = darwinModules;
  };

  homesById = lib.mapAttrs' (_: home: lib.nameValuePair (frameworkLib.homeId home) home) cfg.homes;
  resolveHome =
    host: id:
    homesById.${id}
      or (throw "nix-config-framework: host '${host.name}' attaches unknown home '${id}'; known homes: ${lib.concatStringsSep ", " (attrNames homesById)}");

  # Arguments every generated configuration receives, attached homes included.
  commonArgs =
    { system, perSystemArgs }:
    cfg.extraSpecialArgs
    // {
      inherit inputs self system;
      inherit (perSystemArgs) inputs' self';
    };
  # Arguments that differ between the homes of one host.
  targetArgs =
    kind: target: configName:
    cfg.extraSpecialArgsFor { inherit kind target; }
    // {
      inherit configName;
      targetName = target.name;
    };

  homeIdentity =
    {
      home,
      system,
      username ? home.username,
    }:
    { lib, ... }: {
      home = {
        username = lib.mkForce username;
        homeDirectory = lib.mkForce (frameworkLib.homeDirectoryFor { inherit home system username; });
        uid = lib.mkIf (home.uid != null) (lib.mkForce home.uid);
      };
      programs.home-manager.enable = lib.mkDefault true;
    };

  attachedHome =
    host: username: connection:
    let
      home = resolveHome host connection.config;
    in
    {
      imports = [
        (homeIdentity {
          inherit home username;
          inherit (host) system;
        })
      ]
      ++
        lib.warnIf (!home.standalone && home.nixpkgsArgs != { })
          "nix-config-framework: home '${home.name}' sets nixpkgsArgs, which attached homes ignore; configure the host instead."
          (frameworkLib.targetModules home ++ connection.extraModules);
      _module.args = targetArgs "home" home (frameworkLib.homeId home) // home.extraSpecialArgs;
      assertions = [
        {
          assertion = builtins.elem host.system home.systems;
          message = "Home '${home.name}' supports ${lib.concatStringsSep ", " home.systems}, but host '${host.name}' supplies ${host.system} packages.";
        }
      ];
    };

  homeManagerModule =
    platform: perSystemArgs: host:
    let
      accounts = lib.filterAttrs (_: connection: connection.user != null) host.homes;
      loginShells = lib.unique (
        lib.filter (shell: shell != null) (
          map (connection: connection.user.shell or null) (lib.attrValues accounts)
        )
      );
    in
    { lib, ... }:
    {
      imports = [ host.inputs.home-manager."${platform}Modules".home-manager ];
      home-manager = {
        useGlobalPkgs = lib.mkDefault true;
        useUserPackages = lib.mkDefault true;
        backupFileExtension = lib.mkDefault "hm.old";
        # Every attached home shares these, and they take precedence over
        # `_module.args`, so arguments specific to one home belong in
        # `attachedHome`.
        extraSpecialArgs =
          commonArgs {
            inherit (host) system;
            inherit perSystemArgs;
          }
          // host.homeManagerExtraSpecialArgs;
        users = lib.mapAttrs (attachedHome host) host.homes;
      };
      users.users = lib.mapAttrs (
        username: connection:
        connection.user
        // lib.optionalAttrs (!(connection.user ? home)) {
          # Ahead of the default NixOS derives from the name of a normal user.
          home = lib.mkOverride 900 (
            frameworkLib.homeDirectoryFor {
              home = resolveHome host connection.config;
              inherit (host) system;
              inherit username;
            }
          );
        }
      ) accounts;
    }
    // lib.optionalAttrs (platform == "darwin" && loginShells != [ ]) {
      # macOS accepts a login shell only when /etc/shells lists it, which
      # nix-darwin generates from this option.
      environment.shells = loginShells;
    };

  mkHost =
    platform: host:
    withSystem host.system (
      perSystemArgs:
      host.builder {
        inherit (host) system;
        specialArgs =
          commonArgs {
            inherit (host) system;
            inherit perSystemArgs;
          }
          // targetArgs platform host host.name
          // {
            inherit homeModules homesById;
          }
          // host.specialArgs;
        modules = [
          { networking.hostName = lib.mkDefault host.hostName; }
          { nixpkgs = host.nixpkgsArgs; }
        ]
        ++ lib.optional (platform == "nixos") {
          nixpkgs = {
            hostPlatform = lib.mkDefault host.system;
            buildPlatform = lib.mkIf (host.buildSystem != null) (lib.mkDefault host.buildSystem);
          };
        }
        ++ lib.optional (host.homes != { }) (homeManagerModule platform perSystemArgs host)
        ++ frameworkLib.targetModules host;
      }
    );

  mkStandaloneHome =
    system: home:
    withSystem system (
      perSystemArgs:
      home.inputs.home-manager.lib.homeManagerConfiguration {
        pkgs = import home.inputs.nixpkgs (
          import ./flake/platform-args.nix {
            buildSystem = if home.buildSystem != null then home.buildSystem else system;
            hostSystem = system;
          }
          // home.nixpkgsArgs
        );
        extraSpecialArgs =
          commonArgs { inherit perSystemArgs system; }
          // targetArgs "home" home (frameworkLib.homeId home)
          // home.extraSpecialArgs;
        modules = [ (homeIdentity { inherit home system; }) ] ++ frameworkLib.targetModules home;
      }
    );

  standaloneHomes = lib.filterAttrs (_: home: home.standalone) homesById;

  targetOption =
    class: modules: description:
    mkOption {
      type = types.lazyAttrsOf (
        frameworkLib.targetType {
          inherit class inputs;
          inherit (config) systems;
          modules = [ cfg.defaults.${class} ];
          specialArgs = {
            inherit
              flake-parts-lib
              inputs
              modules
              root
              self
              withSystem
              ;
          };
        }
      );
      default = { };
      inherit description;
    };
  defaultsOption =
    class:
    mkOption {
      type = types.deferredModule;
      default = { };
      example = lib.literalExpression "{ modules = [ ./modules/baseline.nix ]; }";
      description = ''
        Module merged into every ${class} target. Its `modules` follow those of
        the target unless ordered with `lib.mkBefore`. It can also declare
        options, which lets an extension read further settings from target
        specifications.
      '';
    };
in
{
  imports = [
    inputs.flake-parts.flakeModules.modules
  ]
  ++ lib.optional (inputs ? home-manager) inputs.home-manager.flakeModules.home-manager
  ++ lib.optional (inputs ? nix-darwin) inputs.nix-darwin.flakeModules.nix-darwin;

  options.nixConfigFramework = {
    root = mkOption {
      type = types.path;
      description = "Repository root containing modules/, hosts/, and homes/.";
    };
    hosts = {
      nixos = targetOption "nixos" nixosModules ''
        NixOS hosts, exported as `nixosConfigurations`. Each directory below
        {file}`hosts/nixos/` with a {file}`default.nix` defines one.
      '';
      darwin = targetOption "darwin" darwinModules ''
        nix-darwin hosts, exported as `darwinConfigurations`. Each directory
        below {file}`hosts/darwin/` with a {file}`default.nix` defines one.
      '';
    };
    homes = targetOption "home" homeModules ''
      Home Manager homes. Each directory below {file}`homes/` with a
      {file}`default.nix` defines one.
    '';
    defaults = lib.genAttrs [ "nixos" "darwin" "home" ] defaultsOption;
    extraSpecialArgs = mkOption {
      type = types.lazyAttrsOf types.raw;
      default = { };
      description = "Arguments supplied to every generated NixOS, nix-darwin, and Home Manager module.";
    };
    publishedModuleArgs = mkOption {
      type = types.lazyAttrsOf types.raw;
      default = { };
      example = lib.literalExpression "{ inputs = _: inputs; }";
      description = ''
        Module arguments bound into the exported modules below {file}`modules/`.
        Each value receives the arguments of the evaluating module system and
        returns the value of the named argument. Bound values replace those of
        the consumer.
      '';
    };
    extraSpecialArgsFor = mkOption {
      type = types.addCheck types.raw builtins.isFunction;
      default = _: { };
      description = "Function receiving { kind, target } and returning target-specific special arguments.";
    };
    inventory = mkOption {
      type = types.lazyAttrsOf types.raw;
      readOnly = true;
      description = "Module catalogs and evaluated target specifications, for extensions in the same flake.";
    };
  };

  config = {
    systems = lib.mkDefault [
      "x86_64-linux"
      "aarch64-linux"
      "aarch64-darwin"
    ];
    nixConfigFramework = {
      hosts = {
        nixos = frameworkLib.discoverTargets (root + "/hosts/nixos");
        darwin = frameworkLib.discoverTargets (root + "/hosts/darwin");
      };
      homes = frameworkLib.discoverTargets (root + "/homes");
      inventory = {
        modules = moduleCatalog;
        homes = homesById;
        inherit (cfg) hosts;
      };
    };
    # The home-manager command and `nix build` look here first. It is the only
    # place that can hold a home which supports several systems.
    perSystem = { system, ... }: {
      legacyPackages =
        let
          homes = lib.filterAttrs (_: home: builtins.elem system home.systems) standaloneHomes;
        in
        lib.optionalAttrs (homes != { }) {
          homeConfigurations = lib.mapAttrs (_: mkStandaloneHome system) homes;
        };
    };
    flake = {
      modules = moduleCatalog;
      nixosModules = modulesFor "nixos" "nixos";
      homeModules = modulesFor "home" "homeManager";
      darwinModules = modulesFor "darwin" "darwin";
      homeConfigurations = lib.mapAttrs (_: home: mkStandaloneHome home.system home) (
        lib.filterAttrs (_: home: home.system != null) standaloneHomes
      );
      nixosConfigurations = lib.mapAttrs (_: mkHost "nixos") cfg.hosts.nixos;
      darwinConfigurations = lib.mapAttrs (_: mkHost "darwin") cfg.hosts.darwin;
    };
  };
}
