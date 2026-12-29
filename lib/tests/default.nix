{ lib }:
let
  framework = import ../. { inherit lib; };
  generic = framework.mkModuleSet ./fixture/modules/nixos;
  shared = framework.mkSharedModuleSet {
    root = ./fixture/modules/shared;
    class = "nixos";
    args = { };
  };
  policy = framework.mkModuleSet ./policy/group;
  publish = framework.publishModule {
    scope = ./policy/publish/scope;
    args.publisher = _: "published";
  };
  # Evaluate target specifications the way the flake module does.
  targets =
    {
      class ? "home",
      modules ? [ ],
      definitions,
    }:
    (lib.evalModules {
      modules = [
        {
          options.targets = lib.mkOption {
            type = lib.types.lazyAttrsOf (
              framework.targetType {
                inherit class modules;
                inputs.nixpkgs.lib.nixosSystem = _: "nixpkgs";
                systems = [
                  "x86_64-linux"
                  "aarch64-darwin"
                ];
                specialArgs = {
                  modules.example = "selected";
                  label = "provided";
                };
              }
            );
          };
          config.targets = definitions;
        }
      ];
    }).config.targets;
  discovered = targets { definitions = framework.discoverTargets ./fixture/targets; };
  home = definition: (targets { definitions.work = definition; }).work;
  nixos =
    definition:
    (targets {
      class = "nixos";
      definitions.server = definition;
    }).server;
  cases = {
    testDefaultPrecedence = {
      expr = (framework.mkModuleSet ./policy/default-root).group;
      expected = ./policy/default-root/group;
    };
    testHiddenAndArchiveFiles = {
      expr = framework.recursiveNixFiles ./policy/group;
      expected = [
        ./policy/group/child.nix
        ./policy/group/default.nix
      ];
    };
    testSelectorCollision = {
      expr = framework.mkModuleSet ./policy/collision;
      expectedError.type = "ThrownError";
      expectedError.msg = ".*duplicate generated selector 'group-alpha' from .*group/alpha.nix and .*group-alpha.nix.*";
    };
    testPolicySelectors = {
      expr = builtins.attrNames policy;
      expected = [ "child" ];
    };
    testSelectors = {
      expr = builtins.attrNames generic;
      expected = [
        "group"
        "group-alpha"
        "group-beta"
      ];
    };
    testImportOrder = {
      expr = generic.group.imports;
      expected = [
        ./fixture/modules/nixos/group/alpha.nix
        ./fixture/modules/nixos/group/beta.nix
      ];
    };
    testSharedClass = {
      expr = builtins.attrNames shared;
      expected = [ "cross" ];
    };
    testMissingRoot = {
      expr = framework.mkModuleSet ./fixture/missing;
      expected = { };
    };
    testMissingClass = {
      expr = framework.mkSharedModuleSet {
        root = ./fixture/modules/shared;
        class = "absent";
        args = { };
      };
      expected = { };
    };
    testDisjoint = {
      expr = framework.disjoint { alpha = 1; } { beta = 2; };
      expected = {
        alpha = 1;
        beta = 2;
      };
    };
    testDisjointCollision = {
      expr = framework.disjoint { alpha = 1; } { alpha = 2; };
      expectedError.type = "ThrownError";
      expectedError.msg = ".*duplicate module selector.*alpha.*";
    };
    testTargetModules = {
      expr = framework.targetModules {
        modules = [ "selected" ];
        localModules = [ "local" ];
      };
      expected = [
        "selected"
        "local"
      ];
    };
    testDiscoveredTargets = {
      expr = {
        names = builtins.attrNames discovered;
        inherit (discovered.sample) name username modules;
        path = toString discovered.sample.path;
        localFiles = map baseNameOf discovered.sample.localModules;
      };
      expected = {
        names = [ "sample" ];
        name = "sample";
        username = "provided";
        modules = [ "selected" ];
        path = toString ./fixture/targets/sample;
        localFiles = [ "settings.nix" ];
      };
    };
    testUnknownTargetSetting = {
      expr =
        (home {
          username = "alice";
          unknownSetting = false;
        }).username;
      expectedError.type = "ThrownError";
      expectedError.msg = ".*targets.work.unknownSetting' does not exist.*";
    };
    testMissingTargetSetting = {
      expr = (nixos { }).system;
      expectedError.msg = ".*targets.server.system' was accessed but has no value defined.*";
    };
    testTargetDefaults = {
      expr =
        let
          target =
            (targets {
              modules = [
                {
                  options.secret = lib.mkOption { type = lib.types.str; };
                  config.modules = lib.mkBefore [ "baseline" ];
                }
              ];
              definitions.work = {
                username = "alice";
                modules = [ "own" ];
                secret = "declared by an extension";
              };
            }).work;
        in
        {
          inherit (target) modules secret;
        };
      expected = {
        modules = [
          "baseline"
          "own"
        ];
        secret = "declared by an extension";
      };
    };
    testPortableHome = {
      expr =
        let
          portable = home { username = "alice"; };
        in
        {
          id = framework.homeId portable;
          inherit (portable) systems;
          directories = map (
            system:
            framework.homeDirectoryFor {
              inherit system;
              home = portable;
            }
          ) portable.systems;
          attachedAs = framework.homeDirectoryFor {
            system = "x86_64-linux";
            home = portable;
            username = "bob";
          };
        };
      expected = {
        id = "alice@work";
        systems = [
          "x86_64-linux"
          "aarch64-darwin"
        ];
        directories = [
          "/home/alice"
          "/Users/alice"
        ];
        attachedAs = "/home/bob";
      };
    };
    testSingleSystemHome = {
      expr = {
        inherit
          (home {
            username = "alice";
            system = "aarch64-linux";
          })
          systems
          ;
        directory = framework.homeDirectoryFor {
          system = "x86_64-linux";
          home = home {
            username = "alice";
            homeDirectory = "/srv/alice";
          };
        };
      };
      expected = {
        systems = [ "aarch64-linux" ];
        directory = "/srv/alice";
      };
    };
    testHostDefaults = {
      expr =
        let
          host = nixos {
            system = "x86_64-linux";
            homes.alice.config = "alice@work";
          };
        in
        {
          inherit (host) hostName;
          builder = host.builder { };
          inherit (host.homes.alice) config user;
        };
      expected = {
        hostName = "server";
        builder = "nixpkgs";
        config = "alice@work";
        user = null;
      };
    };
    testHostOverrides = {
      expr = {
        custom = (nixos { builder = _: "vendor"; }).builder { };
        stable = (nixos { inputs.nixpkgs.lib.nixosSystem = _: "stable"; }).builder { };
      };
      expected = {
        custom = "vendor";
        stable = "stable";
      };
    };
    testMissingFlakeInput = {
      expr = (nixos { }).inputs.home-manager;
      expectedError.type = "ThrownError";
      expectedError.msg = ".*'server' needs a flake input named 'home-manager'.*";
    };
    testPublishedArguments = {
      expr = (publish ./policy/publish/scope/inside.nix { }).value;
      expected = "published";
    };
    testPublishLeavesOutsideModules = {
      expr = (publish (import ./policy/publish/outside.nix) { publisher = "consumer"; }).value;
      expected = "consumer";
    };
    testMisspelledClass = {
      expr = framework.mkSharedModuleSet {
        root = ./policy/typo;
        class = "nixos";
        args = { };
      };
      expectedError.type = "ThrownError";
      expectedError.msg = ".*unknown shared module key.*home-manager.*";
    };
    testNestedDefaultNamedByDirectory = {
      expr = (framework.mkModuleSet ./policy/nested).group.imports;
      expected = [ ./policy/nested/group/feature ];
    };
    testAggregate = {
      expr = framework.aggregate [
        "first"
        "second"
      ];
      expected = {
        imports = [
          "first"
          "second"
        ];
      };
    };
  };
in
cases
