# The Static Linux SDK artifactbundle, made usable by nixpkgs' swift.
#
# `src` is the tack pin: swift.org's tarball, unpacked. --swift-sdks-path
# reads a directory of *.artifactbundle in place, which also sidesteps SDK
# installs being per-$HOME.
#
# Ships musl sysroots for both triples, but no XCTest or swift-testing --
# hence no unit tests against musl.
{
  pkgs,
  src,
  # The pin's url, to check it names the Swift nixpkgs ships.
  url,
}: let
  inherit (pkgs.swift) version;
  name = "swift-${version}-RELEASE_static-linux-0.1.0";
  llvm = pkgs.swiftPackages.llvmPackages;
in
  # Its modules are compiled by one exact Swift; another one refuses them.
  assert pkgs.lib.assertMsg (pkgs.lib.hasInfix "/${name}.artifactbundle" url)
  "swift-static-sdk pin is not Swift ${version} (nixpkgs' swift); bump its url in .tack/pins.toml, then `tack update --accept swift-static-sdk`";
    pkgs.stdenvNoCC.mkDerivation {
      pname = "swift-static-linux-sdk";
      inherit version src;

      dontUnpack = true;
      dontBuild = true;
      dontFixup = true; # target sysroot: nothing here executes on the host

      installPhase = ''
        # configuration/ holds per-user overrides. SwiftPM creates it on every
        # --swift-sdks-path read and warns when it cannot; empty means none.
        mkdir -p $out/configuration $out/${name}.artifactbundle
        cp -r $src/. $out/${name}.artifactbundle/
        chmod -R u+w $out
        musl=$out/${name}.artifactbundle/${name}/swift-linux-musl

        # toolset.json's rootPath, empty upstream so the swift.org toolchain's
        # own clang is used. nixpkgs' clang is a cc-wrapper that forces host
        # glibc crt1.o and GNU ld into the link, so give the SDK an unwrapped
        # clang with the flags swift.org's <triple>-clang.cfg would add.
        bin=$musl/swift.xctoolchain/usr/bin
        for t in clang clang++; do
          cat > $bin/$t <<EOF
        #!${pkgs.runtimeShell}
        exec ${llvm.clang-unwrapped}/bin/$t -rtlib=compiler-rt -stdlib=libc++ \
          -fuse-ld=lld -unwindlib=libunwind -lc++abi -static \
          -Wno-unused-command-line-argument "\$@"
        EOF
          chmod +x $bin/$t
        done
        ln -s ${llvm.lld}/bin/ld.lld $bin/ld.lld

        # nixpkgs' ClangImporter adds host glibc headers -idirafter whenever
        # arch and OS match the host, ignoring the libc -- so x86_64 musl gets
        # them and aarch64 does not. musl has no sys/cdefs.h, which libdispatch
        # probes with __has_include and then finds glibc's. Empty is what
        # musl's absence means.
        #
        # This patches one header. Every other glibc header musl lacks still
        # leaks into x86_64 only: swift-system's io_uring probe differs between
        # the arches, and `import CoreFoundation` (via execinfo.h) does not
        # compile for x86_64. Nothing imports it today. The real fix is in
        # nixpkgs; see nix/README.md.
        for a in x86_64 aarch64; do
          : > $musl/musl-1.2.5.sdk/$a/usr/include/sys/cdefs.h
        done
      '';
    }
