{ lib }:
let
  inherit (builtins)
    attrNames
    concatLists
    filter
    isFunction
    listToAttrs
    pathExists
    readDir
    ;
  inherit (lib) hasPrefix hasSuffix removeSuffix;

  targets = import ./targets.nix { inherit lib; };

  visible = name: !(hasPrefix "." name) && name != "archive";
  entries = path: if pathExists path then readDir path else { };
  nixFile = name: type: type == "regular" && hasSuffix ".nix" name && visible name;
  directory = name: type: type == "directory" && visible name;

  uniqueAttrs =
    values:
    let
      names = map (value: value.name) values;
      grouped = lib.groupBy (value: value.name) values;
      duplicate = lib.findFirst (name: builtins.length grouped.${name} > 1) null names;
    in
    if duplicate != null then
      throw "nix-config-framework: duplicate generated selector '${duplicate}' from ${
        lib.concatMapStringsSep " and " (value: toString value.source) grouped.${duplicate}
      }; rename one of them"
    else
      listToAttrs (map (value: removeAttrs value [ "source" ]) values);

  recursiveNixFiles =
    path:
    let
      directoryEntries = entries path;
    in
    concatLists (
      map (
        name:
        let
          type = directoryEntries.${name};
          child = path + "/${name}";
        in
        if nixFile name type then
          [ child ]
        else if directory name type then
          recursiveNixFiles child
        else
          [ ]
      ) (attrNames directoryEntries)
    );

  aggregate = paths: { imports = paths; };

  # A directory's selector and `imports = [ ./dir ]` name it by the directory, so
  # an aggregate must too, or the module system declares its options twice.
  moduleFiles =
    path:
    map (file: if baseNameOf file == "default.nix" then dirOf file else file) (recursiveNixFiles path);

  selectorEntries =
    root:
    let
      go =
        path: relativeSegments:
        let
          directoryEntries = entries path;
        in
        concatLists (
          map (
            name:
            let
              type = directoryEntries.${name};
              child = path + "/${name}";
              segment = if nixFile name type then removeSuffix ".nix" name else name;
              key = lib.concatStringsSep "-" (relativeSegments ++ [ segment ]);
            in
            if nixFile name type then
              if name == "default.nix" then
                [ ]
              else
                [
                  {
                    inherit key child;
                    kind = "file";
                  }
                ]
            else if directory name type then
              # A directory without modules, such as program sources, is not a
              # selector.
              lib.optional (recursiveNixFiles child != [ ]) {
                inherit key child;
                kind = "directory";
              }
              ++ go child (relativeSegments ++ [ name ])
            else
              [ ]
          ) (attrNames directoryEntries)
        );
    in
    go root [ ];

  mkModuleSet =
    root:
    uniqueAttrs (
      map (entry: {
        name = entry.key;
        source = entry.child;
        value =
          if entry.kind == "file" then
            entry.child
          else if pathExists (entry.child + "/default.nix") then
            entry.child
          else
            aggregate (moduleFiles entry.child);
      }) (selectorEntries root)
    );

  normalizeEnvelope = args: value: if isFunction value then value args else value;

  classes = [
    "nixos"
    "homeManager"
    "darwin"
  ];

  # A misspelled class key would otherwise drop the module without a message.
  # Helper files share the tree, so only reject keys that are evidently meant
  # to be classes: near misses, and extra keys next to a real class.
  checkEnvelope =
    path: envelope:
    let
      names = attrNames envelope;
      unknown = filter (name: !(builtins.elem name classes)) names;
      normalized = name: lib.toLower (builtins.replaceStrings [ "-" "_" ] [ "" "" ] name);
      nearMisses = filter (
        name:
        builtins.elem (normalized name) [
          "nixos"
          "homemanager"
          "home"
          "darwin"
          "nixdarwin"
        ]
      ) unknown;
      invalid = if builtins.length unknown < builtins.length names then unknown else nearMisses;
    in
    if invalid != [ ] then
      throw "nix-config-framework: ${toString path}: unknown shared module key(s) ${lib.concatStringsSep ", " invalid}; expected ${lib.concatStringsSep ", " classes}"
    else
      envelope;

  # Give a module a source location and a deduplication key without adding an
  # import level, which would reorder merged list and string definitions.
  tagModule =
    { file, key }:
    module:
    let
      tag =
        value:
        value
        // {
          _file = value._file or file;
          key = value.key or key;
        };
    in
    if lib.isFunction module then
      lib.setFunctionArgs (args: tag (module args)) (lib.functionArgs module)
    else if builtins.isAttrs module then
      tag module
    else
      module;

  # Bind a publisher's module arguments into a module and everything it imports
  # from below `scope`, so consumers need not supply them. Binding happens when
  # the module function is called, so the arguments work inside `imports`, which
  # `_module.args` cannot do. Modules from outside `scope` are left alone; a
  # function without named arguments records no origin and counts as inside.
  publishModule =
    { scope, args }:
    let
      prefix = "${toString scope}/";
      inScope = file: hasPrefix prefix (toString file);
      # Named arguments record the file their function was written in.
      writtenOutside =
        module:
        let
          formals = lib.functionArgs module;
          positions = map (name: builtins.unsafeGetAttrPos name formals) (attrNames formals);
        in
        positions != [ ] && lib.all (position: position != null && !inScope position.file) positions;
      publish =
        module:
        if builtins.isPath module || builtins.isString module then
          if inScope module then
            tagModule {
              file = toString module;
              key = toString module;
            } (publish (import module))
          else
            module
        else if lib.isFunction module && !writtenOutside module then
          lib.setFunctionArgs
            (
              moduleArgs:
              let
                result = module (moduleArgs // builtins.mapAttrs (_: argument: argument moduleArgs) args);
              in
              # Leave a curried result for the module system to report.
              if lib.isFunction result then result else publish result
            )
            # `pkgs` is always requested so that argument functions can read it.
            (
              removeAttrs (lib.functionArgs module) (attrNames args)
              // {
                pkgs = (lib.functionArgs module).pkgs or false;
              }
            )
        else if
          builtins.isAttrs module && module ? imports && (!(module ? _file) || inScope module._file)
        then
          module // { imports = map publish module.imports; }
        else
          module;
    in
    publish;

  mkSharedModuleSet =
    {
      root,
      class,
      args,
    }:
    let
      select =
        path:
        let
          envelope = normalizeEnvelope args (import path);
        in
        if builtins.isAttrs envelope && (checkEnvelope path envelope) ? ${class} then
          # A path value already has a location and a key.
          if builtins.isPath envelope.${class} then
            envelope.${class}
          else
            tagModule {
              file = toString path;
              key = "${toString path}#${class}";
            } envelope.${class}
        else
          null;
      selectMany = paths: filter (value: value != null) (map select paths);
    in
    uniqueAttrs (
      lib.concatMap (
        entry:
        let
          value =
            if entry.kind == "file" then
              select entry.child
            else if pathExists (entry.child + "/default.nix") then
              select entry.child
            else
              aggregate (selectMany (moduleFiles entry.child));
        in
        if value == null then
          [ ]
        else
          [
            {
              name = entry.key;
              source = entry.child;
              inherit value;
            }
          ]
      ) (selectorEntries root)
    );

  disjoint =
    left: right:
    let
      overlap = filter (name: builtins.hasAttr name left) (attrNames right);
    in
    if overlap != [ ] then
      throw "nix-config-framework: duplicate module selector(s): ${lib.concatStringsSep ", " overlap}"
    else
      left // right;

  # Specification modules for the directories below `root` that have a
  # `default.nix`, for definitions of type `targetType`.
  discoverTargets =
    root:
    lib.mapAttrs
      (
        name: _:
        let
          path = root + "/${name}";
        in
        {
          _file = toString (path + "/default.nix");
          imports = [ (path + "/default.nix") ];
          inherit path;
          localModules = recursiveNixFiles (path + "/local");
        }
      )
      (
        lib.filterAttrs (name: type: directory name type && pathExists (root + "/${name}/default.nix")) (
          entries root
        )
      );
in
targets
// {
  inherit
    aggregate
    discoverTargets
    disjoint
    mkModuleSet
    mkSharedModuleSet
    publishModule
    recursiveNixFiles
    ;
}
