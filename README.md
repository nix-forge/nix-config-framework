# nix-config-framework

[![OpenSSF Baseline](https://www.bestpractices.dev/projects/14641/baseline)](https://www.bestpractices.dev/en/projects/14641/baseline-2)
[![OpenSSF Developer Best Practices](https://www.bestpractices.dev/projects/14641/badge)](https://www.bestpractices.dev/en/projects/14641/passing)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/nix-forge/nix-config-framework/badge)](https://scorecard.dev/viewer/?uri=github.com/nix-forge/nix-config-framework)

`nix-config-framework` is a small flake-parts framework for convention-based
NixOS, Home Manager, and nix-darwin configurations. It discovers reusable
features from paths and leaves each target's `default.nix` as the single place
that selects features.

Start with the
[complete minimal consumer](https://nix-forge.github.io/nix-config-framework/getting-started/),
then use the reference below. Read [compatibility and upgrades](docs/compatibility.md)
before changing inputs. For one small home profile, ordinary module imports
may be all you need.

## Use it

Add the framework to a flake and make its core inputs follow your pins:

```nix
inputs.nix-config-framework.url = "github:nix-forge/nix-config-framework/v0.1.12";
inputs.nix-config-framework.inputs.nixpkgs.follows = "nixpkgs";
inputs.nix-config-framework.inputs.flake-parts.follows = "flake-parts";
inputs.nix-config-framework.inputs.home-manager.follows = "home-manager";
inputs.nix-config-framework.inputs.nix-darwin.follows = "nix-darwin";

# inside flake-parts mkFlake
imports = [ inputs.nix-config-framework.flakeModules.default ];
nixConfigFramework.root = ./.;
# Optional project-specific helpers for discovered modules:
# nixConfigFramework.extraSpecialArgs.myLib = myLib;
```

This reference describes the main branch. `v0.1.12`, the latest tag, predates
`publishedModuleArgs`, the export checks and typed targets described below. Pin
a later revision to use them, and read
[the upgrade notes](docs/compatibility.md#typed-targets) first.

When using a git submodule, add `self.submodules = true;` to the root flake so
the module source is available to Nix.

## Layout and selectors

```text
modules/{nixos,home,darwin,shared}/
hosts/{nixos,darwin}/<host>/{default.nix,local/}
homes/<profile>/{default.nix,local/}
```

`modules/nixos/hardware/sound/pipewire.nix` is selectable as
`hardware-sound-pipewire`. Selecting `hardware-sound` imports every Nix file
below that directory when it has no `default.nix`. A directory with a
`default.nix` is a deliberate feature boundary: selecting it imports that
default module, while its children remain independently selectable variants.

`modules/shared/foo.nix` returns an envelope with any combination of `nixos`,
`homeManager`, and `darwin` modules. Only the matching class is exported.
Variants such as `home-manager`, and unknown keys beside a class key, are
errors; a file with only some other key is treated as a helper. Outside
`shared/` envelopes, every `.nix` file below `modules/` is a public selector, so
give helper files a leading dot. A directory without `.nix` files is not a
selector.

Every file beneath a target's `local/` directory is imported automatically after
its selected generic features. Keep helpers and inactive experiments outside
`local/` (for example under `archive/`).

## Reusable modules

Exported modules are meant to work in a flake that shares nothing with yours.

- Name options after the program or service only when the module wraps that one
  program. Put your own policy under a single root that belongs to your
  repository, so that it cannot collide with future nixpkgs or Home Manager
  options.
- Depend only on `config`, `lib`, `pkgs`, `options` and declared options. Import
  the modules whose options you set.
- Declare anything a host may change as an option with a default, and set
  policy with `lib.mkDefault`.
- Do not require an overlay from the consumer. Use a package option whose
  default the publisher supplies.

A module that needs publisher values, such as `inputs` or a helper library,
receives them through `publishedModuleArgs`:

```nix
nixConfigFramework.publishedModuleArgs = {
  inputs = _: inputs;
  myLib = _: myLib;
};
```

The framework binds these into the exports and into every module they import
from below `modules/`, including inside `imports`. Each value is a function of
the consumer's module arguments, so it can extend `pkgs`:
`pkgs = args: args.pkgs // { my-tool = ...; };`.

## Target specifications

Each target is a small module. A misspelled or unknown setting is an error that
names the file. The
[options reference](https://nix-forge.github.io/nix-config-framework/options/)
lists every setting; these are the usual ones:

```nix
# homes/work/default.nix
{ modules, ... }: {
  username = "alice";
  modules = with modules; [ shells-zsh dev-git ];
}

# hosts/nixos/laptop/default.nix
{ modules, ... }: {
  system = "x86_64-linux";
  modules = with modules; [ base ];
  homes.alice = {
    config = "alice@work";
    user = { isNormalUser = true; extraGroups = [ "wheel" ]; };
  };
}
```

A specification can use the arguments `modules` (the selectors of its class),
`inputs`, `self`, `root`, `lib`, `withSystem` and `name`, and `config` for its
own settings. Like any module, it can use `imports` to share settings with
other targets.

### Homes

A home that sets no `system` is portable. Its home directory follows the
platform, one definition can be attached to Linux and macOS hosts alike, and it
is exported for every system in `systems`:

```sh
home-manager switch --flake .#alice@work
nix build '.#homeConfigurations."alice@work".activationPackage'
```

Both commands find it below `legacyPackages.<system>.homeConfigurations`,
because the top-level `homeConfigurations` output has one entry per name and so
cannot hold a package set for each system. A home that sets `system` appears in
both places. Set `system` when a home works on one platform only, and
`homeDirectory` when it is not the platform's usual path.

Set `standalone = false` on a home that is intended to run only through an
attached NixOS or nix-darwin host. This is appropriate for profiles that depend
on host-managed services or privileged volatile secret storage.

### Hosts

The framework supplies defaults for `networking.hostName`,
`home-manager.useGlobalPkgs`, `home-manager.useUserPackages` and
`home-manager.backupFileExtension`. Set any of them in a module to override it.

A host is assembled by the `nixpkgs`, `home-manager` and `nix-darwin` inputs of
your flake. To keep one host on another release, replace them together:

```nix
{ inputs, ... }: {
  system = "x86_64-linux";
  inputs = {
    nixpkgs = inputs.nixpkgs-stable;
    home-manager = inputs.home-manager-stable;
  };
}
```

A board or vendor flake with its own constructor goes in `builder`, a function
that receives `system`, `specialArgs` and `modules`:

```nix
{ inputs, ... }: {
  system = "aarch64-linux";
  builder = inputs.vendor.lib.nixosSystem;
}
```

On nix-darwin, the framework adds the `user.shell` of every attached home to
`environment.shells`, so that macOS accepts it as a login shell. nix-darwin
changes the shell of an account only when `users.knownUsers` lists it; otherwise
run `chsh` once.

### Shared defaults and extensions

`nixConfigFramework.defaults.{nixos,darwin,home}` is a module merged into every
target of that class. Use it for modules that all targets select:

```nix
nixConfigFramework.defaults.nixos.modules = [ ./modules/nixos/baseline.nix ];
```

They follow the target's own modules; wrap the list in `lib.mkBefore` to put
them first. The same module can declare options, which is how an extension adds
settings to specifications. It reads them from `nixConfigFramework.hosts` and
`nixConfigFramework.homes`:

```nix
nixConfigFramework.defaults.nixos.options.rack = lib.mkOption {
  type = lib.types.str;
  description = "Rack that holds the machine.";
};
```

Those two options also accept targets that have no directory, such as a
generated fleet:

```nix
nixConfigFramework.hosts.nixos = lib.genAttrs [ "node1" "node2" ] (_: {
  system = "x86_64-linux";
  modules = [ ./node.nix ];
});
```

### Compose modules

The framework discovers reusable modules into the upstream flake-parts options
`flake.nixosModules`, `flake.homeModules`, and `flake.darwinModules`. It uses
the NixOS option built into flake-parts and imports the Home Manager and
nix-darwin flake-parts modules when the flake has `home-manager` and
`nix-darwin` inputs, so leave out an input that no target needs. The nix-darwin
input must include
[nix-darwin #1690](https://github.com/nix-darwin/nix-darwin/pull/1690).

Define a name in one of those options to add a selector or contribute to a
discovered module. For example, if `modules/home/workstation.nix` defines
a home module, a flake-parts module can extend it:

```nix
{
  flake.homeModules.workstation.home.sessionVariables.EDITOR = "vim";
}
```

A home target that selects `modules.workstation` gets both contributions,
whether it runs standalone or is attached to a host. Each target chooses which
selectors to use. The composed catalogs are also available through
`flake.modules.{nixos,homeManager,darwin}` and
`config.nixConfigFramework.inventory.modules`.

The assembled targets are exported as `nixosConfigurations`,
`darwinConfigurations`, and `homeConfigurations`.

### Supported systems

The default system set is `x86_64-linux`, `aarch64-linux`, and `aarch64-darwin`.
Intel macOS consumers should pin a nixpkgs release that still supports
`x86_64-darwin` and override the flake-parts `systems` option explicitly.

## Tests

`nix flake check` runs static checks and the nix-unit library suite in
`lib/tests/`. Run `nix build .#checks.x86_64-linux.lib-tests` for the focused
suite, or `nix-unit --flake '.#libTests'` in the development shell. Cases exercise
library discovery, selectors and composition; no module or consumer integration
fixtures run. Module assertions still reject invalid settings during normal
configuration evaluation.

## Native and cross builds

Ordinary flake outputs use their native platform. `lib.packagesFor` accepts an
explicit Linux `buildSystem` and `hostSystem`: matching architectures stay
native, while different architectures select cross-compilation in either
direction. Documentation-only packages run natively on the selected worker.
CPU emulation is separate and only needed to execute foreign target programs.
