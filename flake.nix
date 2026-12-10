{
  # One Swift, nixpkgs', pinned by tack (.tack/pins.toml), on every system.
  #
  #   default (x86_64-linux)    static musl binary, needs nothing installed
  #   munin-static-{amd64,arm64} same, both crossed from x86_64-linux
  #   default (others)          dynamic build, what `swift build` makes
  #
  # See nix/README.md.

  # Pins live in .tack/pins.toml; `tack update` moves them. Consumers cannot
  # replace nixpkgs or the Static SDK: the SDK must match nixpkgs' Swift, and
  # example/content is the baseline for this nixpkgs' libvips. Hence no
  # placeholder inputs, and both are dropped from tack overrides, so an
  # `[all_follow]` on nixpkgs upstream leaves munin alone.

  outputs = {self, ...} @ args: let
    inputs = (import ./.tack) {
      overrides = removeAttrs (args.tackOverrides or {}) ["nixpkgs" "swift-static-sdk"];
      flakeInputs = args;
    };
    inherit (inputs) nixpkgs;
    inherit (nixpkgs) lib;

    # Not flake-utils' defaultSystems: nixpkgs throws on x86_64-darwin at
    # `import`.
    systems = [
      "x86_64-linux"
      "aarch64-linux"
      "aarch64-darwin"
    ];

    # Both static triples cross from here; the musl C closure is only
    # assembled for this build platform.
    buildSystem = "x86_64-linux";

    pkgsFor = system: import nixpkgs {inherit system;};
    buildPkgs = pkgsFor buildSystem;

    # Allowlists, so an unrelated edit does not rebuild: example/ is hundreds
    # of megabytes, and `src = self` makes every README commit a fresh build.
    only = root: paths:
      lib.fileset.toSource {
        inherit root;
        fileset = lib.fileset.unions paths;
      };

    swiftPaths = [./Sources ./Tests ./Package.swift ./Package.resolved];
    src = only ./. swiftPaths;
    testSrc = only ./. (swiftPaths ++ [./example]);
    lintSrc = only ./. [./Sources ./.swiftlint.yml]; # .swiftlint.yml includes Sources only
    exampleSrc = lib.fileset.toSource {
      root = ./example;
      fileset = lib.fileset.difference ./example ./example/content;
    };

    # A fixed-output fetch; nixpkgs' swiftpm unpack hook lays it out as an
    # already-resolved workspace. The name carries Package.resolved's digest:
    # with a fixed name, a pin change under a stale hash silently reuses the
    # old store path instead of failing on the hash.
    swiftpmDepsFor = pkgs:
      pkgs.swiftPackages.fetchSwiftPMDeps {
        inherit src;
        name = "munin-swiftpm-deps-${builtins.substring 0 12 (builtins.hashFile "sha256" ./Package.resolved)}";
        hash = "sha256-/Nx9n5DvFMzFzBqkESEu6hsGv4HmdIFTRWKbRzViH8Q=";
      };

    dynamicFor = pkgs:
      import ./nix/munin.nix {
        inherit pkgs src testSrc;
        swiftpmDeps = swiftpmDepsFor pkgs;
      };

    sdk = import ./nix/sdk.nix {
      pkgs = buildPkgs;
      src = inputs.swift-static-sdk;
      inherit (inputs._meta.swift-static-sdk) url;
    };

    staticFor = arch:
      import ./nix/munin-static.nix {
        pkgs = buildPkgs;
        inherit src arch sdk;
        swiftpmDeps = swiftpmDepsFor buildPkgs;
      };

    emulatorFor = arch:
      if arch == "x86_64"
      then null
      else "${buildPkgs.qemu-user}/bin/qemu-${arch}";

    galleryFor = arch: name: gallery:
      import ./nix/gallery.nix {
        pkgs = buildPkgs;
        name = "${name}-${arch}";
        inherit gallery;
        munin = staticFor arch;
        emulator = emulatorFor arch;
      };

    # Every generated file byte-identical to the committed baseline, so a
    # libvips or encoder change shows up on the commit that bumps nixpkgs.
    # Both triples diff the same tree: they agree byte for byte.
    #
    # Then PNG, WebP and TIFF from other people's encoders (see
    # nix/testdata/README.md): example/ is all JPEG, so a JPEG-only libvips
    # passes the diff. Munin names each output after its source extension, so
    # this covers load and save.
    smokeCheck = arch: let
      formats = galleryFor arch "formats" ./nix/testdata/formats;
    in
      buildPkgs.runCommand "munin-smoke-${arch}" {
        nativeBuildInputs = [buildPkgs.diffutils];
      } ''
        # --no-dereference: the *_original files are relative links into album/,
        # which neither tree here contains.
        diff -r --no-dereference ${./example/content} ${galleryFor arch "example" exampleSrc} || {
          echo "FAIL: output differs from example/content." >&2
          echo "      If the change is intended: nix run .#regen-example-content" >&2
          exit 1
        }

        magic() { od -An -v -tx1 -N "''${2:-4}" -j "''${3:-0}" "$1" | tr -d ' \n'; }
        fail() { echo "FAIL: $1 thumbnail is not a $1 file" >&2; exit 1; }
        fmt=${formats}/formats/Formats
        [ "$(magic $fmt/png_sample_100.png)" = 89504e47 ] || fail PNG
        [ "$(magic $fmt/webp_sample_100.webp)" = 52494646 ] || fail WebP
        [ "$(magic $fmt/webp_sample_100.webp 4 8)" = 57454250 ] || fail WebP
        case "$(magic $fmt/tiff_sample_100.tif)" in 49492a00|4d4d002a) ;; *) fail TIFF ;; esac

        touch $out
      '';
  in {
    packages = lib.genAttrs systems (system: let
      pkgs = pkgsFor system;
      dynamic = dynamicFor pkgs;
    in
      {
        munin-dynamic = dynamic;
        default = dynamic;
      }
      // lib.optionalAttrs (system == buildSystem) rec {
        munin-static-amd64 = staticFor "x86_64";
        munin-static-arm64 = staticFor "aarch64";
        default = munin-static-amd64;
        # Documented for downstream flakes before default existed; keep it.
        munin = munin-static-amd64;

        # What example/content should be; `nix run .#regen-example-content`
        # writes it there.
        example-content = galleryFor "x86_64" "example" exampleSrc;

        # Separate attr so a bad download.swift.org fetch fails in seconds.
        swift-static-sdk = sdk;
      });

    apps.${buildSystem}.regen-example-content = {
      type = "app";
      program = toString (buildPkgs.writeShellScript "regen-example-content" ''
        set -euo pipefail
        # Munin's own root only: this rm -rf would take any other
        # project's example/content just as readily.
        [ -f Package.swift ] && [ -d Sources/MuninKit ] && [ -d example/album ] ||
          { echo "run from the root of a munin checkout" >&2; exit 1; }
        # Stage in a private directory, then swap atomically: a failed copy
        # or an interruption never leaves example/content missing or half
        # written, and no existing path is deleted to make room.
        export PATH=${buildPkgs.coreutils}/bin:$PATH
        stage=$(mktemp -d example/.content-regen.XXXXXX)
        trap 'rm -rf "$stage"' EXIT
        cp -r --no-preserve=mode ${self.packages.${buildSystem}.example-content} "$stage/content"
        if [ -e example/content ]; then
          mv -T --exchange --no-copy "$stage/content" example/content || {
            echo "atomic exchange failed (NFS cannot do it); example/content is unchanged." >&2
            echo "regenerate from a checkout on a local filesystem." >&2
            exit 1
          }
        else
          mv -T --no-copy "$stage/content" example/content
        fi
        echo "review with: git status --short example/content"
      '');
    };

    # munin-gallery, not munin: nixpkgs' `munin` is the resource monitoring
    # tool, and shadowing it would swap a monitoring host's daemon.
    #
    # Ignores final/prev and uses this flake's pinned nixpkgs on purpose:
    # thumbnails are a function of the libvips version, and example/content is
    # the baseline for that one.
    overlays.default = _final: prev:
      lib.optionalAttrs (prev.stdenv.hostPlatform.system == buildSystem) {
        munin-gallery = staticFor "x86_64";
      };

    checks = lib.genAttrs systems (system:
      {
        unit = (dynamicFor (pkgsFor system)).tests.unit;
      }
      // lib.optionalAttrs (system == buildSystem) {
        smoke-amd64 = smokeCheck "x86_64";
        smoke-arm64 = smokeCheck "aarch64";

        # Not --strict: that promotes the current warnings to errors.
        lint =
          buildPkgs.runCommand "munin-swiftlint" {
            nativeBuildInputs = [buildPkgs.swiftlint];
          } ''
            cd ${lintSrc}
            swiftlint lint --no-cache
            touch $out
          '';
      });

    devShells = lib.genAttrs systems (system: let
      pkgs = pkgsFor system;
    in {
      # The package's own stdenv and inputs, so `swift build` here links what
      # the package links -- with an rpath, so the binary runs.
      default = (pkgs.mkShell.override {inherit (pkgs.swiftPackages) stdenv;}) {
        inputsFrom = [(dynamicFor pkgs)];
        # swift-format only on Linux: cache.nixos.org has no Darwin build, and
        # building it there needs Xcode's dsymutil.
        packages =
          [pkgs.swiftlint]
          ++ lib.optional pkgs.stdenv.hostPlatform.isLinux pkgs.swiftPackages.swift-format;
        # nixpkgs' Foundation reads TZDIR and /etc/zoneinfo; see ExifDateTests.
        MUNIN_FOUNDATION_READS_TZDIR = "1";
      };
    });
  };
}
