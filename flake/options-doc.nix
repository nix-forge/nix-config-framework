# Markdown reference of the framework's flake-parts options.
{
  inputs,
  lib,
  pkgs,
}:
let
  repository = "https://github.com/nix-forge/nix-config-framework/blob/main";
  source = toString ../.;
  inherit
    (inputs.flake-parts.lib.evalFlakeModule { inherit inputs; } {
      imports = [ ../flake-module.nix ];
      # Any directory without targets or modules will do.
      nixConfigFramework.root = ./.;
    })
    options
    ;
  reference = pkgs.nixosOptionsDoc {
    options = { inherit (options) nixConfigFramework; };
    warningsAreErrors = true;
    transformOptions =
      option:
      option
      // {
        declarations = map (
          declaration:
          let
            path = lib.removePrefix "${source}/" (toString declaration);
          in
          {
            name = path;
            url = "${repository}/${path}";
          }
        ) option.declarations;
      };
  };
in
pkgs.runCommand "nix-config-framework-options.md" { } ''
  {
    echo '# Options reference'
    echo
    echo 'These options belong to the flake-parts module. The settings below'
    echo '`nixConfigFramework.homes.<name>` and `nixConfigFramework.hosts.<class>.<name>`'
    echo 'are those of a target'"'"'s `default.nix`.'
    echo
    cat ${reference.optionsCommonMark}
  } > "$out"
''
