# The factory: maintenance mode, composed from layers to order, by Nix alone. (Talos Linux has an
# Image Factory, a service; here the same is a function, and Nix's store is its cache.)
#
#   base        the system of maintenance.nix: the same for every fleet, so built and stored once
#   extensions  each a NixOS module: a file in extensions/ here, or in the fleet repo's own
#               extensions/ folder. Each becomes a layer: the store paths it adds to the base, which
#               Nix works out. So it is built once too, whatever it is combined with
#   custom      the last layer: what is only there for this combination (its configuration, the
#               kernel parameters, the fleet's installer.nix); a few kilobytes, mostly
#   identity    who the machine is: added when an image is written (lib/fleet/image.nix) or a machine
#               switched over; never in a store
#
# What is asked for is a schematic: the architecture, the extensions, the kernel parameters. Its id is made
# from its content, so the same schematic is the same image, wherever it is built.
#
# The kernel unpacks the layers over one another into memory, agent/init.go stacks the stores, and
# starts the system that the kernel command line names.
{
  nixpkgs,
  # The fleet repo's own: a folder of <name>.nix files, or null.
  ownExtensions ? null,
}:
let
  inherit (nixpkgs) lib;
  filesIn =
    dir:
    lib.mapAttrs' (f: _: lib.nameValuePair (lib.removeSuffix ".nix" f) (dir + "/${f}")) (
      lib.filterAttrs (f: _: lib.hasSuffix ".nix" f) (builtins.readDir dir)
    );
  catalogue =
    filesIn ./extensions
    // lib.optionalAttrs (ownExtensions != null && builtins.pathExists ownExtensions) (
      filesIn ownExtensions
    );
  # Its first comment says what it is for: the catalogue shows that.
  describe =
    file:
    let
      lines = lib.splitString "\n" (builtins.readFile file);
      end = lib.lists.findFirstIndex (l: !lib.hasPrefix "#" l) 0 lines;
      comment = lib.take end lines;
    in
    lib.concatMapStringsSep " " (l: lib.trim (lib.removePrefix "#" l)) comment;
  extension =
    name:
    catalogue.${name}
      or (throw "fleet.installer.extensions: there is no extension '${name}'. There are: ${lib.concatStringsSep ", " (lib.attrNames catalogue)}. (Your own: extensions/<name>.nix in the fleet repo)");

  systemOf =
    system: modules:
    lib.nixosSystem {
      inherit system;
      modules = [ ./maintenance.nix ] ++ modules;
    };
  targets = [
    "x86_64-linux"
    "aarch64-linux"
  ];
  bases = lib.genAttrs targets (
    system:
    systemOf system [
      {
        # It stays small: none of these comes in by accident.
        system.forbiddenDependenciesRegexes = lib.mkOverride 40 [
          "perl"
          "python3"
          "-gcc-[0-9.]*$"
        ];
      }
    ]
  );
  # Each extension on the base alone: what it adds is its layer.
  alone = lib.genAttrs targets (system: lib.mapAttrs (_: file: systemOf system [ file ]) catalogue);
  kernelOf = s: s.config.system.build.kernel.drvPath;

  # A store in one file: the paths in LIST.
  squash =
    pkgs: name: list:
    let
      bcj = if pkgs.stdenv.hostPlatform.isAarch64 then "arm64" else "x86";
    in
    pkgs.runCommand name { nativeBuildInputs = [ pkgs.squashfsTools ]; } ''
      ${list}
      mkdir $out
      # What nobody reads here is left out of the packages. (Nix's database does not know, so
      # nothing may be copied out of this store: the install never does, agent/install.go.)
      cat > skip <<'EOF'
      ... share/doc
      ... share/man
      ... share/info
      ... share/locale
      ... share/i18n
      ... share/gtk-doc
      ... share/bash-completion
      ... share/zsh
      ... share/fish
      ... share/factory
      ... lib/gconv
      ... lib/udev/hwdb.d
      ... lib/pkgconfig
      ... include
      EOF
      mksquashfs $(cat paths) $out/store.squashfs -no-hardlinks -keep-as-directory \
        -all-root -b 1048576 -comp xz -Xbcj ${bcj} -Xdict-size 100% -wildcards -ef skip -no-recovery -quiet -no-progress \
        -processors $NIX_BUILD_CORES
    '';
  closureOf = pkgs: s: pkgs.closureInfo { rootPaths = [ s.config.system.build.toplevel ]; };
  # The boot loader has the kernel already: not a second time in the store.
  kernelPath =
    pkgs: s:
    pkgs.writeText "kernel-path" "${builtins.unsafeDiscardStringContext s.config.system.build.kernel.outPath}\n";
  # What the kernel unpacks into memory. The stores in it are compressed already.
  initrd =
    pkgs: name: fill:
    pkgs.runCommand name { nativeBuildInputs = [ pkgs.cpio ]; } ''
      mkdir root && cd root
      ${fill}
      find . | sort | cpio -o -H newc -R 0:0 --quiet --reproducible > $out
    '';

  # A base system as an initrd: the first program, the drivers it needs, and the store.
  baseLayer =
    pkgs: s:
    let
      store = squash pkgs "fleet-base-store" ''
        grep -vxFf ${kernelPath pkgs s} ${closureOf pkgs s}/store-paths > paths
      '';
    in
    initrd pkgs "fleet-base.img" ''
      cp ${lib.getExe s.config.system.build.fleetAgent} init
      mkdir stores && cp ${store}/store.squashfs stores/00-base.squashfs
      mkdir modules
      for m in loop squashfs overlay erofs; do
        ${pkgs.kmod}/bin/modprobe --show-depends -d ${s.config.system.modulesTree} -S ${s.config.boot.kernelPackages.kernel.modDirVersion} $m
      done | awk '$1 == "insmod" && !seen[$2]++ { print $2 }' | while read -r m; do
        cp "$m" modules/
        basename "$m" >> modules/order
      done
    '';

  # An extension's layer: what it adds to the base, less what belongs to that one system (its
  # configuration: of no use in another combination).
  extensionPaths =
    pkgs: base: s: name:
    pkgs.runCommand "fleet-extension-${name}-paths" { } ''
      sort ${closureOf pkgs base}/store-paths ${kernelPath pkgs s} > base
      sort ${closureOf pkgs s}/store-paths | comm -23 - base |
        { grep -vE '^/nix/store/[^-]*-(nixos-system-|etc|system-path|unit-|system-units|user-units|X-Restart|closure-info|activate|dry-activate|boot\.json|kernel-modules|system-generators|system-shutdown|tmpfiles|dbus-1|linux-.*-modules-shrunk|firmware$)' || true; } > $out
    '';
  extensionLayer =
    pkgs: name: paths:
    initrd pkgs "fleet-extension-${name}.img" ''
      if [ -s ${paths} ]; then
        mkdir stores && cp ${
          squash pkgs "fleet-extension-${name}" "cp ${paths} paths"
        }/store.squashfs stores/10-${name}.squashfs
      fi
    '';
in
rec {
  # The catalogue: { <name> = what it is for; }.
  extensions = lib.mapAttrs (_: describe) catalogue;

  # What identifies an image: { id, system, extensions, kernelParams }.
  schematic =
    {
      system,
      extensions ? [ ],
      kernelParams ? [ ],
      ...
    }:
    let
      # Their order means nothing, and neither does naming one twice.
      content = {
        inherit system kernelParams;
        extensions = lib.sort lib.lessThan (lib.unique extensions);
      };
    in
    content
    // {
      id = builtins.substring 0 12 (builtins.hashString "sha256" (builtins.toJSON content));
    };

  # compose <schematic> (and `modules`, for what only this fleet adds): the image, as
  #   boot    kernel, initrds in order (`layers`), command line; for a boot loader
  #   pxe     the same for a network boot: kernel, one initrd, an iPXE script
  #   kexec   the same with what loads it over a running system
  compose =
    args@{
      system,
      modules ? [ ],
      ...
    }:
    let
      plan = schematic args;
      pkgs = nixpkgs.legacyPackages.${system};
      full = systemOf system (
        map extension plan.extensions
        ++ [
          {
            boot = { inherit (plan) kernelParams; };
            environment.etc."fleet-schematic.json".text = builtins.toJSON plan;
          }
        ]
        ++ modules
      );
      inherit (full) config;
      # An extension with a kernel of its own (ZFS) needs a base with that kernel: then the base is
      # that extension's, and so shared by all images that have it.
      own = lib.filter (e: kernelOf alone.${system}.${e} != kernelOf bases.${system}) plan.extensions;
      base =
        if kernelOf full == kernelOf bases.${system} then
          bases.${system}
        else
          lib.findFirst (s: kernelOf s == kernelOf full) full (map (e: alone.${system}.${e}) own);

      # An extension is a layer of its own if it was built for this kernel.
      layered = lib.filter (e: kernelOf alone.${system}.${e} == kernelOf base) plan.extensions;
      pathsOf = lib.genAttrs layered (e: extensionPaths pkgs base alone.${system}.${e} e);
      custom = initrd pkgs "fleet-custom.img" ''
        mkdir stores
        cp ${
          squash pkgs "fleet-custom-store" ''
            sort ${closureOf pkgs base}/store-paths ${kernelPath pkgs full} ${
              lib.concatMapStringsSep " " toString (lib.attrValues pathsOf)
            } > have
            sort ${closureOf pkgs full}/store-paths | comm -23 - have > paths
            # A store with nothing in it is no archive: the system itself is always here.
            [ -s paths ] || echo ${config.system.build.toplevel} > paths
          ''
        }/store.squashfs stores/90-custom.squashfs
        # What Nix must know of all of them together.
        cp ${closureOf pkgs full}/registration nix-path-registration
      '';
      layers = [
        {
          name = "base";
          file = baseLayer pkgs base;
        }
      ]
      ++ map (e: {
        name = e;
        file = extensionLayer pkgs e pathsOf.${e};
      }) layered
      ++ [
        {
          name = "custom";
          file = custom;
        }
      ];

      kernel = "${base.config.system.build.kernel}/${base.config.system.boot.loader.kernelFile}";
      cmdline = "init=${config.system.build.toplevel}/init ${toString config.boot.kernelParams}";
    in
    {
      inherit config layers;
      schematic = plan;

      boot = pkgs.runCommand "fleet-maintenance-${plan.id}" { } ''
        mkdir $out
        ln -s ${kernel} $out/bzImage
        ${lib.concatMapStrings (l: ''
          ln -s ${l.file} $out/${l.name}.img
          echo ${l.name}.img >> $out/layers
        '') layers}
        echo ${lib.escapeShellArg cmdline} > $out/cmdline
        cp ${pkgs.writeText "schematic.json" (builtins.toJSON plan)} $out/schematic.json
      '';

      pxe = pkgs.runCommand "fleet-maintenance-pxe-${plan.id}" { } ''
        mkdir $out
        cp ${kernel} $out/bzImage
        cat ${lib.concatMapStringsSep " " (l: toString l.file) layers} > $out/initrd
        cat > $out/boot.ipxe <<'EOF'
        #!ipxe
        kernel bzImage ${cmdline} initrd=initrd initrd=identity.img
        initrd initrd
        # Who the machine is (fleet image --format pxe writes it); without it, it joins nothing.
        initrd identity.img ||
        boot
        EOF
      '';

      kexec = pkgs.runCommand "fleet-maintenance-kexec-${plan.id}" { } ''
        mkdir kexec $out
        cat ${lib.concatMapStringsSep " " (l: toString l.file) layers} > kexec/initrd
        cp ${kernel} kexec/bzImage
        cp ${lib.getExe base.config.system.build.fleetAgent} kexec/fleet-maintenance
        cp ${pkgs.pkgsStatic.kexec-tools}/bin/kexec kexec/kexec
        echo ${lib.escapeShellArg cmdline} > kexec/cmdline
        install -m 755 ${./kexec-run.sh} kexec/run
        ${pkgs.shellcheck}/bin/shellcheck kexec/run
        # Hardly compressible any more.
        tar -c kexec | gzip -1 > $out/fleet-maintenance-${system}.tar.gz
      '';
    };
}
