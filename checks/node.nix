{
  pkgs,
  lib,
  meta,
}: let
  inherit (lib) node;
  packageJson.packageManager = "pnpm@${pkgs.pnpm_10.version}";
  toolchain = node.mkNodeToolchain {inherit pkgs packageJson;};
  shell = node.mkNodeDevShell {
    inherit pkgs packageJson;
    extraEnv.HARBOR_NODE_CHECK = "configured";
  };
  shellWithoutLsp = node.mkNodeDevShell {
    inherit pkgs packageJson;
    opencodeLsp.enable = false;
  };
  hasPackage = shell: builtins.elem pkgs.typescript-language-server shell.passthru.devShellSpec.packages;
  fails = value: !(builtins.tryEval (builtins.deepSeq value true)).success;
  # A real consumer still pins pnpm 9. Exercise the Nixpkgs builder override
  # and a frozen offline install, rather than only testing the default tool.
  pinnedPnpm = node.mkPnpmPackage {
    inherit pkgs;
    version = "9.15.4";
    hash = "sha512-stwg4vxys+GISEWbNzWaMgZGY+VielHkx0ssKd2OjgSRSDw6u0B4nP1Xi/Ni+2uoJhsF8Dh9dnku1uI+o7G2oA==";
  };
  pinnedToolchain = node.mkNodeToolchain {
    inherit pkgs;
    pnpm = pinnedPnpm;
    packageJson.packageManager = "pnpm@9.15.4";
  };

  inherit (pkgs.lib) fakeHash hasInfix optionals;
  otherHash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAE=";
  platforms = {
    x86_64-linux = "linux-x64";
    aarch64-linux = "linux-arm64";
    x86_64-darwin = "darwin-x64";
    aarch64-darwin = "darwin-arm64";
  };
  inherit (pkgs.stdenv.hostPlatform) system;
  hashes = (pkgs.lib.mapAttrs (_: _: otherHash) platforms) // {${system} = fakeHash;};
  hashesFile = ./fixtures/pnpm-hashes.json;
  fileHashes = builtins.fromJSON (builtins.readFile hashesFile);

  binaryPkgs = system: {
    stdenv = {
      hostPlatform = {
        inherit system;
        isLinux = pkgs.lib.hasSuffix "-linux" system;
      };
      mkDerivation = args: args;
      cc.cc.lib = "cxx-runtime";
    };
    fetchurl = args: args;
    autoPatchelfHook = "auto-patchelf";
    makeWrapper = "make-wrapper";
    python3 = "python3";
    nodejs = "nodejs";
    nodejs-slim = "nodejs-slim";
  };
  nodeArgs = {
    pkgs = binaryPkgs "x86_64-linux";
    version = "24.0.0";
  };
  pnpmArgs = {
    inherit (nodeArgs) pkgs;
    version = "12.0.0";
  };
  nativePnpm = node.mkPnpmExePackage {
    inherit pkgs;
    inherit (pnpmArgs) version;
    hash = fakeHash;
    nodejs = node.mkNodeBinary {
      inherit pkgs;
      inherit (nodeArgs) version;
      hash = fakeHash;
    };
  };
  depsArgs = {
    pkgs =
      pkgs
      // {
        fetchPnpmDeps = args: (pkgs.fetchPnpmDeps args) // {fetchArgs = args;};
      };
    pname = "harbor-js-pnpm-deps-fixture";
    src = ../templates/node;
    pnpm = nativePnpm;
  };
  passed = name:
    pkgs.runCommand "harbor-js-${name}" {} ''
      mkdir -p "$out"
      echo ok > "$out/result"
    '';
in {
  node-binary-contract = let
    validPlatform = system: platform: let
      pkgs = binaryPkgs system;
      inherit (pkgs.stdenv.hostPlatform) isLinux;
      node24 = node.mkNodeBinary (nodeArgs // {inherit pkgs hashes;});
      node26 = node.mkNodeBinary {
        inherit pkgs;
        version = "26.0.0";
        hash = fakeHash;
        distBaseUrl = "https://mirror.invalid/node";
      };
    in
      node24.src.url
      == "https://nodejs.org/dist/v24.0.0/node-v24.0.0-${platform}.tar.xz"
      && node26.src.url == "https://mirror.invalid/node/v26.0.0/node-v26.0.0-${platform}.tar.xz"
      && node24.src.hash == hashes.${system}
      && node24.passthru.python == pkgs.python3
      && node24.passthru.version == "24.0.0"
      && node24.meta.mainProgram == "node"
      && node24.meta.platforms == builtins.attrNames platforms
      && node24.nativeBuildInputs == optionals isLinux [pkgs.autoPatchelfHook]
      && node24.buildInputs == optionals isLinux [pkgs.stdenv.cc.cc.lib]
      && builtins.all (text: hasInfix text node24.installPhase) [
        "HOST_PATH=\"$out/bin:"
        "patchShebangs --host"
        "npm-cli.js"
        "npx-cli.js"
      ];
  in
    assert builtins.all (x: x) (pkgs.lib.mapAttrsToList validPlatform platforms);
    assert fails (node.mkNodeBinary nodeArgs);
    assert fails (node.mkNodeBinary (nodeArgs
      // {
        inherit hashes;
        hash = fakeHash;
      }));
    assert fails (node.mkNodeBinary (nodeArgs // {hashes.aarch64-linux = fakeHash;}));
    assert fails (node.mkNodeBinary (nodeArgs // {hash = "";}));
    assert fails (node.mkNodeBinary (nodeArgs
      // {
        hash = fakeHash;
        version = "24";
      }));
    assert fails (node.mkNodeBinary (nodeArgs
      // {
        hash = fakeHash;
        pkgs = binaryPkgs "riscv64-linux";
      }));
      passed "node-binary-contract";

  pnpm-exe-contract = let
    validPlatform = system: platform: let
      pkgs = binaryPkgs system;
      inherit (pkgs.stdenv.hostPlatform) isLinux;
      pnpm = node.mkPnpmExePackage (pnpmArgs // {inherit pkgs hashes;});
    in
      pnpm.src.url
      == "https://registry.npmjs.org/@pnpm/exe.${platform}/-/exe.${platform}-12.0.0.tgz"
      && pnpm.src.hash == hashes.${system}
      && pnpm.passthru.nodejs-slim == pkgs.nodejs-slim
      && pnpm.passthru.majorVersion == "12"
      && pnpm.passthru.version == "12.0.0"
      && pnpm.meta.mainProgram == "pnpm"
      && pnpm.nativeBuildInputs == [pkgs.makeWrapper] ++ optionals isLinux [pkgs.autoPatchelfHook]
      && pnpm.buildInputs == optionals isLinux [pkgs.stdenv.cc.cc.lib]
      && hasInfix ''makeWrapper "$out/bin/pnpm" "$out/bin/pnpx" --add-flag "dlx"'' pnpm.installPhase;
    mirrorPackage = node.mkPnpmExePackage (pnpmArgs
      // {
        hash = fakeHash;
        registryUrl = "https://mirror.invalid";
        nodejs = "custom-node";
      });
    urlPackage = node.mkPnpmExePackage (pnpmArgs
      // {
        pkgs = builtins.removeAttrs pnpmArgs.pkgs ["nodejs-slim"];
        hash = fakeHash;
        url = "https://mirror.invalid/custom.tgz";
      });
  in
    assert builtins.all (x: x) (pkgs.lib.mapAttrsToList validPlatform platforms);
    assert mirrorPackage.src.url == "https://mirror.invalid/@pnpm/exe.linux-x64/-/exe.linux-x64-12.0.0.tgz";
    assert mirrorPackage.passthru.nodejs-slim == "custom-node";
    assert urlPackage.src.url == "https://mirror.invalid/custom.tgz";
    assert urlPackage.passthru.nodejs-slim == pnpmArgs.pkgs.nodejs;
    assert fails (node.mkPnpmExePackage pnpmArgs);
    assert fails (node.mkPnpmExePackage (pnpmArgs
      // {
        inherit hashes;
        hash = fakeHash;
      }));
    assert fails (node.mkPnpmExePackage (pnpmArgs // {hashes = [];}));
    assert fails (node.mkPnpmExePackage (pnpmArgs // {hashes.aarch64-linux = fakeHash;}));
    assert fails (node.mkPnpmExePackage (pnpmArgs
      // {
        hash = fakeHash;
        version = "latest";
      }));
    assert fails (node.mkPnpmExePackage (pnpmArgs
      // {
        hash = fakeHash;
        version = "11.0.0";
      }));
    assert fails (node.mkPnpmExePackage (pnpmArgs
      // {
        hash = fakeHash;
        pkgs = binaryPkgs "riscv64-linux";
      }));
      passed "pnpm-exe-contract";

  pnpm-hash-contract = assert node.readPnpmHashes {path = hashesFile;} == fileHashes;
  assert node.readPnpmHashes {inherit hashes;} == hashes;
  assert node.readPnpmHashes {
    inherit system;
    path = hashesFile;
  }
  == fileHashes.${system};
  assert node.readPnpmHashes {inherit system hashes;} == fakeHash;
  assert fails (node.readPnpmHashes {});
  assert fails (node.readPnpmHashes {
    inherit hashes;
    path = hashesFile;
  });
  assert fails (node.readPnpmHashes {
    inherit hashes;
    system = "riscv64-linux";
  });
  assert fails (node.readPnpmHashes {hashes = [];});
  assert fails (node.readPnpmHashes {hashes.x86_64-linux = "sha256-";});
  assert fails (node.readPnpmHashes {
    inherit system;
    hashes = hashes // {riscv64-linux = "not-a-hash";};
  });
    passed "pnpm-hash-contract";

  pnpm-deps-contract = let
    fileDeps = node.mkPnpmDeps (depsArgs // {inherit hashesFile;});
    mapDeps = node.mkPnpmDeps (depsArgs
      // {
        inherit hashes;
        fetcherVersion = 4;
        version = "1.2.3";
      });
    directDeps = node.mkPnpmDeps (depsArgs
      // {
        hash = otherHash;
        pnpmWorkspaces = ["fixture"];
        prePnpmInstall = "echo fixture";
        pnpmInstallFlags = ["--ignore-scripts"];
        extraArgs.version = "4.5.6";
      });
  in
    assert fileDeps.outputHash == fileHashes.${system};
    assert fileDeps.fetchArgs.fetcherVersion == 4;
    assert !(fileDeps.fetchArgs ? version);
    assert mapDeps.outputHash == fakeHash;
    assert mapDeps.fetchArgs.version == "1.2.3";
    assert directDeps.outputHash == otherHash;
    assert directDeps.fetchArgs.pnpm == nativePnpm;
    assert directDeps.fetchArgs.version == "4.5.6";
    assert directDeps.fetchArgs.pnpmWorkspaces == ["fixture"];
    assert directDeps.fetchArgs.prePnpmInstall == "echo fixture";
    assert directDeps.fetchArgs.pnpmInstallFlags == ["--ignore-scripts"];
    assert fails (node.mkPnpmDeps depsArgs);
    assert fails (node.mkPnpmDeps (depsArgs
      // {
        inherit hashes;
        hash = fakeHash;
      }));
    assert fails (node.mkPnpmDeps (depsArgs // {inherit hashes hashesFile;}));
    assert fails (node.mkPnpmDeps (depsArgs
      // {
        inherit hashesFile;
        hash = fakeHash;
      }));
    assert fails (node.mkPnpmDeps (depsArgs // {hash = "sha256-";}));
    assert fails (node.mkPnpmDeps (depsArgs
      // {
        hash = fakeHash;
        fetcherVersion = 0;
      }));
    assert fails (node.mkPnpmDeps (depsArgs
      // {
        hash = fakeHash;
        fetcherVersion = "4";
      }));
      passed "pnpm-deps-contract";

  node-contract = assert node.readPnpmVersion {inherit packageJson;} == pkgs.pnpm_10.version;
  assert fails (node.readPnpmVersion {packageJson.packageManager = "pnpm@latest";});
  assert fails (node.readPnpmVersion {packageJson.packageManager = "yarn@1.22.0";});
  assert fails (node.readPnpmVersion {packageJson = {};});
  assert fails (node.mkNodeToolchain {
    inherit pkgs;
    packageJson.packageManager = "pnpm@0.0.0";
  });
  assert toolchain.nodejs == pkgs.nodejs;
  assert !(pkgs.lib.hasInfix "pnpm install" shell.passthru.devShellSpec.shellHook);
  # OpenCode gets a TypeScript server (and other editors find it on PATH)
  # unless the profile is disabled.
  assert hasPackage shell;
  assert pkgs.lib.hasInfix "OPENCODE_CONFIG_CONTENT" shell.passthru.devShellSpec.shellHook;
  assert !(hasPackage shellWithoutLsp);
  assert !(pkgs.lib.hasInfix "OPENCODE_CONFIG_CONTENT" shellWithoutLsp.passthru.devShellSpec.shellHook);
    pkgs.runCommand "harbor-js-node-contract" {
      nativeBuildInputs = toolchain.packages;
    } ''
      test "$(node --version)" = "v${toolchain.nodejs.version}"
      test "$(pnpm --version)" = "${toolchain.pnpm.version}"
      mkdir -p "$out"
      echo ok > "$out/result"
    '';

  node-dev-shell = meta.devShellTests.mkCheck {
    inherit pkgs shell;
    name = "harbor-js-node-dev-shell";
    commands = ["node" "npm" "pnpm" "typescript-language-server"];
    env.HARBOR_NODE_CHECK = "configured";
  };

  # The merged OpenCode config points the typescript server at the binary the
  # shell puts on PATH, and keeps an existing caller config.
  node-opencode-typescript-lsp =
    pkgs.runCommand "harbor-js-node-opencode-typescript-lsp" {
      nativeBuildInputs = shell.nativeBuildInputs ++ [pkgs.jq];
    } ''
        export HOME="$TMPDIR" XDG_CACHE_HOME="$TMPDIR"
        export OPENCODE_CONFIG_CONTENT='{"lsp":{"caller":{"command":["caller-lsp"]}}}'
        ${shell.passthru.devShellSpec.shellHook}
        server="$(jq -er '.lsp.typescript.command[0]' <<<"$OPENCODE_CONFIG_CONTENT")"
        test -x "$server"
        test "$server" = "$(command -v typescript-language-server)"
        jq -e '.lsp.caller.command == ["caller-lsp"]' <<<"$OPENCODE_CONFIG_CONTENT" >/dev/null
      jq -e '.lsp.rust.command == ["rust-analyzer"]' <<<"$OPENCODE_CONFIG_CONTENT" >/dev/null
        mkdir -p "$out"
        echo ok > "$out/result"
    '';

  pnpm-pinned-install = pkgs.runCommand "harbor-js-pnpm-pinned-install" ({
      nativeBuildInputs = pinnedToolchain.packages;
    }
    // pinnedToolchain.env) ''
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME" fixture
    cd fixture
    cp ${../templates/node/package.json} package.json
    cp ${../templates/node/index.test.js} index.test.js
    cat > pnpm-lock.yaml <<'LOCK'
    lockfileVersion: '9.0'

    settings:
      autoInstallPeers: true
      excludeLinksFromLockfile: false

    importers:

      .: {}
    LOCK
    cp pnpm-lock.yaml original-lock.yaml
    test "$(pnpm --version)" = '9.15.4'
    pnpm install --frozen-lockfile --offline --ignore-scripts
    diff -u original-lock.yaml pnpm-lock.yaml
    cmp pnpm-lock.yaml original-lock.yaml
    pnpm test
    mkdir -p "$out"
    echo ok > "$out/result"
  '';
}
