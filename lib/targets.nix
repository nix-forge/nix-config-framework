# Typed target specifications. A host or home specification is a small module of
# its own, so that misspelled settings are errors, specifications can share
# defaults, and extensions can declare further options.
{ lib }:
let
  inherit (lib) mkOption types;

  isDarwin = lib.hasSuffix "-darwin";

  defaultHomeDirectory =
    system: username: if isDarwin system then "/Users/${username}" else "/home/${username}";

  # The flakes a class is assembled from, by the usual name of their input.
  flakesFor = {
    nixos = [
      "nixpkgs"
      "home-manager"
    ];
    darwin = [
      "nix-darwin"
      "home-manager"
    ];
    home = [
      "nixpkgs"
      "home-manager"
    ];
  };

  common = { class, inputs }: { name, ... }: {
    options = {
      name = mkOption {
        type = types.str;
        default = name;
        readOnly = true;
        description = "Name of the target, which is that of its directory.";
      };
      path = mkOption {
        type = types.nullOr types.path;
        default = null;
        description = "Directory of a discovered target; `null` for one defined in a flake module.";
      };
      modules = mkOption {
        type = types.listOf types.raw;
        default = [ ];
        example = lib.literalExpression "with modules; [ shells-zsh dev-git ]";
        description = "Modules this target selects, usually from the `modules` argument.";
      };
      localModules = mkOption {
        type = types.listOf types.raw;
        default = [ ];
        defaultText = lib.literalMD "every Nix file below the target's `local/`";
        description = "Modules belonging to this target alone. They are imported after {option}`modules`.";
      };
      nixpkgsArgs = mkOption {
        type = types.lazyAttrsOf types.raw;
        default = { };
        example = lib.literalExpression "{ config.allowUnfree = true; }";
        description =
          if class == "home" then
            "Arguments for importing nixpkgs for a standalone home. An attached home uses its host's packages."
          else
            "Settings for the host's `nixpkgs` options, such as `config` and `overlays`.";
      };
      inputs = lib.genAttrs flakesFor.${class} (
        input:
        mkOption {
          type = types.raw;
          default =
            inputs.${input}
              or (throw "nix-config-framework: ${class} target '${name}' needs a flake input named '${input}'. Add it, or set `inputs.${input}` on the target.");
          defaultText = lib.literalExpression "inputs.${input}";
          example = lib.literalExpression "inputs.${input}-stable";
          description = "The ${input} flake that assembles this target.";
        }
      );
    };
  };

  buildSystem = mkOption {
    type = types.nullOr types.str;
    default = null;
    example = "x86_64-linux";
    description = "System that cross-compiles the target; `null` builds natively.";
  };

  connection.options = {
    config = mkOption {
      type = types.str;
      example = "alice@work";
      description = "Home to attach, as `<username>@<home name>`.";
    };
    user = mkOption {
      type = types.nullOr (types.lazyAttrsOf types.raw);
      default = null;
      example = lib.literalExpression ''{ isNormalUser = true; extraGroups = [ "wheel" ]; }'';
      description = ''
        Settings for this account in the host's `users.users`. The home
        directory follows from the home. With `null`, declare the account in
        the host's own modules.
      '';
    };
    extraModules = mkOption {
      type = types.listOf types.raw;
      default = [ ];
      description = "Home Manager modules added on this host only.";
    };
  };

  # `constructor` is the function of the flake input `flake` that evaluates hosts.
  host = { flake, constructor }: { config, name, ... }: {
    options = {
      system = mkOption {
        type = types.str;
        example = "x86_64-linux";
        description = "System the host runs.";
      };
      hostName = mkOption {
        type = types.str;
        default = name;
        defaultText = lib.literalMD "the target's name";
        description = "Default for `networking.hostName`.";
      };
      builder = mkOption {
        type = types.addCheck types.raw lib.isFunction // {
          description = "function";
        };
        default = config.inputs.${flake}.lib.${constructor};
        defaultText = lib.literalExpression "config.inputs.${flake}.lib.${constructor}";
        description = ''
          Function that evaluates the host from `system`, `specialArgs` and
          `modules`. Set it for a board or vendor flake with its own constructor.
        '';
      };
      specialArgs = mkOption {
        type = types.lazyAttrsOf types.raw;
        default = { };
        description = "Special arguments for this host's modules.";
      };
      homeManagerExtraSpecialArgs = mkOption {
        type = types.lazyAttrsOf types.raw;
        default = { };
        description = "Special arguments for every home attached to this host.";
      };
      homes = mkOption {
        # A connection has an option named `config`, so its value must not be
        # read as a full module.
        type = types.lazyAttrsOf (
          types.submoduleWith {
            shorthandOnlyDefinesConfig = true;
            modules = [ connection ];
          }
        );
        default = { };
        example = lib.literalExpression ''{ alice.config = "alice@work"; }'';
        description = "Homes attached to this host, by account name.";
      };
    };
  };

  classModules = systems: {
    nixos = {
      imports = [
        (host {
          flake = "nixpkgs";
          constructor = "nixosSystem";
        })
      ];
      options = { inherit buildSystem; };
    };

    darwin = host {
      flake = "nix-darwin";
      constructor = "darwinSystem";
    };

    home = { config, ... }: {
      options = {
        inherit buildSystem;
        system = mkOption {
          type = types.nullOr types.str;
          default = null;
          example = "x86_64-linux";
          description = ''
            The only system this home supports. With `null` the home is portable:
            it can be attached to a host of any system in {option}`systems` and
            built standalone for each of them.
          '';
        };
        systems = mkOption {
          type = types.listOf types.str;
          default = if config.system != null then [ config.system ] else systems;
          defaultText = lib.literalMD "{option}`system` if set, otherwise the flake's `systems`";
          description = "Systems this home supports.";
        };
        username = mkOption {
          type = types.str;
          example = "alice";
          description = "Account name of a standalone home, and the first part of the home's identifier.";
        };
        homeDirectory = mkOption {
          type = types.nullOr types.str;
          default = null;
          description = ''
            Absolute home directory. `null` selects `/Users/<username>` on macOS
            and `/home/<username>` elsewhere.
          '';
        };
        uid = mkOption {
          type = types.nullOr types.int;
          default = null;
          description = "Numeric user ID. With `null`, an attached home follows its host.";
        };
        standalone = mkOption {
          type = types.bool;
          default = true;
          description = ''
            Whether to export the home as a `homeConfigurations` entry. Disable
            this for a home that depends on services or storage of its host.
          '';
        };
        extraSpecialArgs = mkOption {
          type = types.lazyAttrsOf types.raw;
          default = { };
          description = ''
            Arguments for this home's modules. In an attached home they are
            unavailable to `imports`, because the host's homes share theirs.
          '';
        };
      };
    };
  };

  /**
    Type of a target specification.

    `class` is `nixos`, `darwin` or `home`. `inputs` supplies the default flakes,
    `systems` the systems of a portable home, `specialArgs` the arguments of
    specification files, and `modules` defaults and extension options.
  */
  targetType =
    {
      class,
      inputs ? { },
      systems ? [ ],
      specialArgs ? { },
      modules ? [ ],
    }:
    types.submoduleWith {
      description = "${class} target";
      inherit specialArgs;
      modules = [
        (common { inherit class inputs; })
        (classModules systems).${class}
      ]
      ++ modules;
    };

  targetModules = spec: spec.modules ++ spec.localModules;

  homeId = home: "${home.username}@${home.name}";

  # An attached home may run under another account name than its own.
  homeDirectoryFor =
    {
      home,
      system,
      username ? home.username,
    }:
    if home.homeDirectory != null then home.homeDirectory else defaultHomeDirectory system username;
in
{
  inherit
    homeDirectoryFor
    homeId
    targetModules
    targetType
    ;
}
