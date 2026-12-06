{
  lib,
  metaDevShell ? null,
  mkTypescriptLsp ? (_: {}),
}: let
  binaryPlatforms = {
    x86_64-linux = "linux-x64";
    aarch64-linux = "linux-arm64";
    x86_64-darwin = "darwin-x64";
    aarch64-darwin = "darwin-arm64";
  };
  supportedSystems = builtins.attrNames binaryPlatforms;
  requirePlatform = caller: system:
    binaryPlatforms.${system}
    or (throw "${caller}: unsupported system `${system}`; supported systems: ${lib.concatStringsSep ", " supportedSystems}");
  isExactVersion = version:
    builtins.isString version
    && builtins.match "[0-9]+[.][0-9]+[.][0-9]+(-[0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?([+][0-9A-Za-z-]+([.][0-9A-Za-z-]+)*)?" version != null;
  countProvided = values: builtins.length (builtins.filter (value: value != null) values);
  isSriHash = value:
    builtins.isString value
    && builtins.match "(md5|sha(1|224|256|384|512))-[A-Za-z0-9+/]+={0,2}" value != null;
  hashForSystem = caller: hashes: system:
    hashes.${
      system
    } or (throw "${caller}: no hash for `${system}`; add it to the manifest. Available systems: ${
      if hashes == {}
      then "(none)"
      else lib.concatStringsSep ", " (builtins.attrNames hashes)
    }");
  resolveBinaryHash = caller: system: hash: hashes: let
    resolved =
      if hash != null
      then hash
      else hashForSystem caller hashes system;
  in
    assert lib.assertMsg (countProvided [hash hashes] == 1)
    "${caller}: provide exactly one of `hash` or `hashes`";
    assert lib.assertMsg (hashes == null || builtins.isAttrs hashes)
    "${caller}: `hashes` must be an attrset keyed by system";
    assert lib.assertMsg (builtins.isString resolved && resolved != "")
    "${caller}: expected a non-empty fixed-output hash for `${system}`"; resolved;
in rec {
  readPnpmVersion = {packageJson}: let
    parsed =
      if builtins.isPath packageJson || builtins.isString packageJson
      then builtins.fromJSON (builtins.readFile packageJson)
      else packageJson;
    manager = parsed.packageManager or null;
    match =
      if builtins.isString manager
      then builtins.match "pnpm@([0-9]+[.][0-9]+[.][0-9]+)([+]sha(224|256|384|512)[.][A-Za-z0-9+/=]+)?" manager
      else null;
  in
    if match == null
    then throw "harbor-js.node.readPnpmVersion: packageManager must pin `pnpm@<major.minor.patch>`"
    else builtins.elemAt match 0;

  mkNodeBinary = {
    pkgs,
    version,
    hash ? null,
    hashes ? null,
    distBaseUrl ? "https://nodejs.org/dist",
    ...
  }: let
    caller = "harbor-js.node.mkNodeBinary";
    inherit (pkgs.stdenv.hostPlatform) system isLinux;
    platform = requirePlatform caller system;
    resolvedHash = resolveBinaryHash caller system hash hashes;
  in
    assert lib.assertMsg (isExactVersion version)
    "${caller}: `version` must pin an exact Node.js version without the `v` prefix";
      builtins.seq platform (builtins.seq resolvedHash (pkgs.stdenv.mkDerivation {
        pname = "nodejs";
        inherit version;
        src = pkgs.fetchurl {
          url = "${distBaseUrl}/v${version}/node-v${version}-${platform}.tar.xz";
          hash = resolvedHash;
        };

        nativeBuildInputs = lib.optionals isLinux [pkgs.autoPatchelfHook];
        buildInputs = lib.optionals isLinux [pkgs.stdenv.cc.cc.lib];
        dontConfigure = true;
        dontBuild = true;

        installPhase = ''
          runHook preInstall
          mkdir -p "$out"
          cp -R bin lib include share "$out/"

          # Pin the npm and Corepack entry points before any automatic shebang fixup.
          for shim in "$out/lib/node_modules/npm/bin/npm-cli.js" \
            "$out/lib/node_modules/npm/bin/npx-cli.js" \
            "$out"/lib/node_modules/corepack/dist/{corepack,pnpm,pnpx,yarn,yarnpkg}.js \
            "$out"/bin/{npm,npx,corepack,pnpm,pnpx,yarn,yarnpkg}; do
            if [[ -f "$shim" && ! -L "$shim" ]]; then
              chmod +x "$shim"
              sed -i "1s|^#!/usr/bin/env node$|#!$out/bin/node|" "$shim"
            fi
          done
          HOST_PATH="$out/bin:''${HOST_PATH:-}" patchShebangs --host "$out"
          runHook postInstall
        '';

        passthru = {
          python = pkgs.python3;
          inherit version;
        };
        meta = {
          mainProgram = "node";
          platforms = supportedSystems;
        };
      }));

  mkPnpmExePackage = {
    pkgs,
    version,
    hash ? null,
    hashes ? null,
    nodejs ? (pkgs.nodejs-slim or pkgs.nodejs),
    registryUrl ? "https://registry.npmjs.org",
    url ? null,
  }: let
    caller = "harbor-js.node.mkPnpmExePackage";
    inherit (pkgs.stdenv.hostPlatform) system isLinux;
    platform = requirePlatform caller system;
    resolvedHash = resolveBinaryHash caller system hash hashes;
    majorVersion = lib.versions.major version;
  in
    assert lib.assertMsg (isExactVersion version && lib.versionAtLeast majorVersion "12")
    "${caller}: `version` must pin an exact pnpm version (12 or newer)";
      builtins.seq platform (builtins.seq resolvedHash (pkgs.stdenv.mkDerivation {
        pname = "pnpm";
        inherit version;
        src = pkgs.fetchurl {
          url =
            if url != null
            then url
            else "${registryUrl}/@pnpm/exe.${platform}/-/exe.${platform}-${version}.tgz";
          hash = resolvedHash;
        };

        nativeBuildInputs = [pkgs.makeWrapper] ++ lib.optionals isLinux [pkgs.autoPatchelfHook];
        buildInputs = lib.optionals isLinux [pkgs.stdenv.cc.cc.lib];
        dontConfigure = true;
        dontBuild = true;

        installPhase = ''
          runHook preInstall
          binary=pnpm
          if [[ ! -f "$binary" ]]; then
            binary=bin/pnpm
          fi
          install -Dm755 "$binary" "$out/bin/pnpm"
          makeWrapper "$out/bin/pnpm" "$out/bin/pnpx" --add-flag "dlx"
          ln -s pnpm "$out/bin/pn"
          ln -s pnpx "$out/bin/pnx"
          runHook postInstall
        '';

        passthru = {
          nodejs-slim = nodejs;
          inherit majorVersion version;
        };
        meta = {
          mainProgram = "pnpm";
          platforms = supportedSystems;
        };
      }));

  readPnpmHashes = {
    path ? null,
    hashes ? null,
    system ? null,
  }: let
    caller = "harbor-js.node.readPnpmHashes";
    manifest =
      if path != null
      then builtins.fromJSON (builtins.readFile path)
      else hashes;
    invalidSystems = builtins.filter (key: !isSriHash manifest.${key}) (builtins.attrNames manifest);
  in
    assert lib.assertMsg (countProvided [path hashes] == 1)
    "${caller}: provide exactly one of `path` or `hashes`";
    assert lib.assertMsg (builtins.isAttrs manifest)
    "${caller}: expected an attrset mapping systems to SRI hashes";
    assert lib.assertMsg (invalidSystems == [])
    "${caller}: expected non-empty SRI hashes for: ${lib.concatStringsSep ", " invalidSystems}";
      if system == null
      then manifest
      else hashForSystem caller manifest system;

  mkPnpmDeps = {
    pkgs,
    pname,
    src,
    pnpm,
    version ? null,
    hash ? null,
    hashes ? null,
    hashesFile ? null,
    fetcherVersion ? 4,
    pnpmWorkspaces ? [],
    prePnpmInstall ? "",
    pnpmInstallFlags ? [],
    extraArgs ? {},
  }: let
    caller = "harbor-js.node.mkPnpmDeps";
    resolvedHash =
      if hash != null
      then hash
      else
        readPnpmHashes {
          path = hashesFile;
          inherit hashes;
          inherit (pkgs.stdenv.hostPlatform) system;
        };
  in
    assert lib.assertMsg (countProvided [hash hashes hashesFile] == 1)
    "${caller}: provide exactly one of `hash`, `hashes`, or `hashesFile`";
    assert lib.assertMsg (builtins.isInt fetcherVersion && fetcherVersion > 0)
    "${caller}: `fetcherVersion` must be a positive integer";
    assert lib.assertMsg (isSriHash resolvedHash)
    "${caller}: expected a non-empty SRI hash";
      pkgs.fetchPnpmDeps (
        extraArgs
        // {
          inherit pname src pnpm fetcherVersion pnpmWorkspaces prePnpmInstall pnpmInstallFlags;
          hash = resolvedHash;
        }
        // lib.optionalAttrs (version != null) {inherit version;}
      );

  # Reuse Nixpkgs' Node-based pnpm builder for older pinned project managers.
  # Version and fixed-output hash are consumer policy, not a mutable Corepack
  # download in a shell hook. Node is supplied once to both the shell and pnpm.
  mkPnpmPackage = {
    pkgs,
    version,
    hash,
    nodejs ? pkgs.nodejs,
  }:
    pkgs.pnpm_10.override {
      inherit version hash;
      nodejs-slim = nodejs;
    };

  mkNodeToolchain = {
    pkgs,
    nodejs ? pkgs.nodejs,
    pnpm ? null,
    packageJson ? null,
    extraPackages ? [],
  }: let
    manager =
      if pnpm != null
      then pnpm
      else pkgs.pnpm_10.override {nodejs-slim = nodejs;};
    requiredVersion =
      if packageJson == null
      then manager.version
      else readPnpmVersion {inherit packageJson;};
  in
    assert lib.assertMsg (manager.version == requiredVersion)
    "harbor-js.node.mkNodeToolchain: pnpm ${manager.version} differs from packageManager ${requiredVersion}; supply a matching `pnpm` package (mkPnpmPackage accepts a version and fixed-output hash)"; {
      inherit nodejs;
      pnpm = manager;
      packages = [nodejs manager] ++ extraPackages;
      env = {
        # Never let pnpm fetch and execute a different manager on entering an
        # unrelated workspace. The selected Nix package remains authoritative.
        npm_config_manage_package_manager_versions = "false";
      };
    };

  mkNodeDevShell = {
    pkgs,
    timeZone ? "UTC",
    nodejs ? pkgs.nodejs,
    pnpm ? null,
    packageJson ? null,
    extraPackages ? [],
    extraEnv ? {},
    extraShellHook ? "",
    opencodeLsp ? {enable = true;},
  }:
    if metaDevShell == null
    then throw "harbor-js.node.mkNodeDevShell requires the harbor-meta flake input"
    else let
      toolchain = mkNodeToolchain {inherit pkgs nodejs pnpm packageJson extraPackages;};
    in
      metaDevShell.mkShell {
        inherit pkgs timeZone extraShellHook;
        inherit (toolchain) packages;
        env = toolchain.env // extraEnv;
        fragments = [(mkTypescriptLsp {inherit pkgs opencodeLsp;})];
      };
}
