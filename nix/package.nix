# package.nix
#
# info:
#   - update-lock.sh will regenerate:
#       pyproject.toml
#       uv.lock
#       make sure you manage these files with git in case
#       we need to go back
#   - myCustomOverrides.nix
#       Useful place to force particular nixpkgs versions
#       of packages such as: torch pyside6 shiboken6 etc.
#
# Usage:
#   nix run                                     # Desktop app (Tauri)
#   nix build .#servePkg                        # Python server environment
#   nix build .#engine-cuda                     # CUDA engine for the selected targets
#   nix build .#vision-cuda                     # CUDA image encoder
#   nix develop                                 # Dev shell with locked Python env
#
# Variants via callPackage or .override:
#   strata = pkgs.callPackage ./nix/package.nix { gpuTargets = [ "120" ]; };
#   strata-cuda = strata.override { gpuTargets = [ "75" ]; };
#   engine = strata.mkEngine {
#     backend = "cuda";
#     cudaArches = [ "75" "86" ];
#     geometry = "q4_lite";          # or geometryFile = /path/to/header.hpp
#     experimentalSm60 = false;      # a non-flash shape and SM60 need a source fix
#   };
#   vision = strata.mkVision { backend = "cuda"; cudaArches = [ "75" "86" ]; };
#
# Leave gpuTargets empty to use every architecture advertised by nixpkgs'
# cudaPackages.flags.cudaCapabilities.  Cards that nixpkgs does not advertise
# still need an explicit target (for example a Tesla P100: [ "60" ]).
#
# nixpkgs config (unfree + CUDA) comes from flake.nix via _module.args.pkgs,
# so callers must pass a pkgs with that config enabled.

# |   Code (sm_XX)  |  Cuda Arch  | Architecture            |
# |:---------------:|:-----------:|-------------------------|
# | 60 (61, 62)     | 6.0 – 6.2   | Pascal                  |
# | 70 (72)         | 7.0 – 7.2   | Volta                   |
# | 75              | 7.5         | Turing                  |
# | 80 (86, 87)     | 8.0 – 8.7   | Ampere                  |
# | 89              | 8.9         | Ada Lovelace            |
# | 90 (90a)        | 9.0         | Hopper                  |
# | 100 (100f, 103) | 10.0 – 10.3 | Blackwell (Data Center) |
# | 110 (110a)      | 11.0        | Blackwell (Edge Device) |
# | 120 (120f, 121) | 12.0 – 12.1 | Blackwell (Workstation) |

{ pkgs
, backend ? "cuda"
, gpuTargets ? [ ]
, cudaPackages ? pkgs.cudaPackages
, rocmPackages ? pkgs.rocmPackages
, engineVersion ? "0.1.74"
, appVersion ? "0.2.28"
}:

let
  inherit (pkgs) lib;

  projectName = "strata";

  # -- Hardware --------------------------------------------------------------
  # `gpuTargets` is the only hardware-specific input. Leave it empty to use
  # every CUDA architecture nixpkgs advertises; set it in flake.nix for a
  # particular card (Pascal sm_60 is not in cudaCapabilities, so P100 users
  # must set gpuTargets = [ "60" ] themselves).
  isCuda = backend == "cuda";
  isRocm = backend == "rocm";

  cmakeArch = a: lib.replaceStrings [ "." "+PTX" ] [ "" "" ] a;
  supportedCudaArches = map cmakeArch (cudaPackages.flags.cudaCapabilities or [ ]);
  targetArches = if gpuTargets == [ ] then supportedCudaArches else map cmakeArch gpuTargets;

  archNumber = a:
    let m = builtins.match "^([0-9]+)" a;
    in if m == null then 999 else lib.toInt (builtins.head m);
  hasBelowSm75 = arches: lib.any (a: archNumber a < 75) arches;

  defaultHipArches = (rocmPackages.clr or { }).localGpuTargets
    or ((rocmPackages.clr or { }).gpuTargets or [ ]);
  targetHipArches = if gpuTargets == [ ] then defaultHipArches else gpuTargets;

  # nixpkgs' cudatoolkit output is already a merged CUDA root (nvcc, headers
  # and libraries); use it as CUDA_HOME instead of merging it a second time.
  cudaRoot = cudaPackages.cudatoolkit;

  platformName = builtins.replaceStrings
    [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ]
    [ "linux-x86_64" "linux-aarch64" "macos-x86_64" "macos-arm64" ]
    pkgs.stdenv.hostPlatform.system;
  manifestBackend = if isRocm then "hip" else backend;
  manifestArches = (lib.optionals (manifestBackend == "cuda") (map (a: "sm_" + a) targetArches))
    ++ (lib.optionals (manifestBackend == "hip") targetHipArches);

  # -- pyproject-nix ecosystem ----------------------------------------------
  pyproject-nix = import (pkgs.fetchgit {
    url = "https://github.com/pyproject-nix/pyproject.nix.git";
    rev = "ddc400a6883b042646d0940e65971bb7f7e96107";
    sha256 = "sha256-vcCAvhtA7hG+/gOge29hYHy7I/dLkIsr5nLx4sFEQic=";
  }) { inherit lib; };

  uv2nix = import (pkgs.fetchgit {
    url = "https://github.com/pyproject-nix/uv2nix.git";
    rev = "a541fda20d6784d88789cfcb221638b7c25a23dd";
    sha256 = "sha256-PeENT3Fu7a7YrX5zIHjdxai8GzPcxpKn+nQsgByhwNo=";
  }) { inherit pyproject-nix lib; };

  pyproject-build-systems = import (pkgs.fetchgit {
    url = "https://github.com/pyproject-nix/build-system-pkgs.git";
    rev = "953d35d03a51dbecaf3feb3fb679eb63e90ebeb4";
    sha256 = "sha256-pyru9MpuXRiyq0Bd4q0nHpL4T6HCuZT4B+alcgAYE4A=";
  }) { inherit pyproject-nix uv2nix lib; };

  # python312: numpy==2.5.3 only ships wheels up to cp312
  python = pkgs.python312;

  workspace = uv2nix.lib.workspace.loadWorkspace {
    workspaceRoot = ./.;
  };

  uvLockedOverlay = workspace.mkPyprojectOverlay {
    sourcePreference = "wheel";
  };

  myCustomOverrides = import ./myCustomOverrides.nix {
    inherit pkgs python;
  };

  pythonSet = (pkgs.callPackage pyproject-nix.build.packages {
    inherit python;
  }).overrideScope (
    lib.composeManyExtensions [
      pyproject-build-systems.overlays.default
      uvLockedOverlay
      myCustomOverrides
    ]
  );

  appPythonEnv = pythonSet.mkVirtualEnv
    "${projectName}-env"
    workspace.deps.default;

  # -- Desktop app (Tauri) --------------------------------------------------
  # Builds the Tauri desktop app and outputs a runnable package.
  # On Linux: produces a directory with the GTK binary and a launcher.
  # On macOS: produces an .app bundle.

  desktopPkg = let
    nodejs = pkgs.nodejs_24;

    # Host frontend: builds the React/Vite UI
    hostDist = pkgs.buildNpmPackage {
      pname = "strata-host";
      version = appVersion;
      src = ../app/host;
      npmDeps = pkgs.fetchNpmDeps {
        src = ../app/host;
        hash = "sha256-2CtpLKkbu6o/K7KkYdlf5C2RY1LiWIwFQP3Qdh0/ZVQ=";
      };

      buildPhase = "npm run build";

      installPhase = "cp -r dist $out";
    };

    # Tauri app: Rust build that packages the frontend + Rust binary
    tauriSrc = pkgs.rustPlatform.buildRustPackage {
      pname = "strata-desktop-src";
      version = appVersion;
      src = ../app/desktop/src-tauri;
      doCheck = false;  # placeholder server triggers test failure

      # Use cargo vendor to fetch deps into Nix store
      # (enabled by default as of nixpkgs 25.05)
      cargoLock = {
        lockFile = ../app/desktop/src-tauri/Cargo.lock;
      };

      # Rust toolchain + pkg-config for GTK/WebKit detection
      nativeBuildInputs = [
        pkgs.cargo
        pkgs.rustc
        pkgs.rustfmt
        pkgs.pkg-config
        pkgs.makeWrapper
      ];

      # Linux: GTK + WebKitGTK for the window
      # macOS: Cocoa + WebKit
      buildInputs = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [
        pkgs.gtk3
        pkgs.webkitgtk_4_1
        pkgs.libnotify
        pkgs.libappindicator
        pkgs.libayatana-appindicator
        pkgs.nss
        pkgs.nspr
        pkgs.alsa-lib
        pkgs.atk
        pkgs.brotli
        pkgs.cups
        pkgs.dbus
        pkgs.expat
        pkgs.fontconfig
        pkgs.freetype
        pkgs.glib
        pkgs.harfbuzz
        pkgs.json_c
        pkgs.libdrm
        pkgs.libepoxy
        pkgs.libglvnd
        pkgs.libjpeg
        pkgs.libpng
        pkgs.libwebp
        pkgs.libxkbcommon
        pkgs.openssl
        pkgs.zlib
        pkgs.zstd
      ] ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
        pkgs.cocoa
        pkgs.webkitgtk
      ];

      # Tauri needs to find the host dist at the path it expects
      # tauri.conf.json says: "frontendDist": "../../host/dist"
      # We create a symlink and patch the config
      # Also create placeholder dirs for resources that don't exist in source
      buildPhase = ''
        # Create a parent directory structure so ../../host works
        mkdir -p ../host
        ln -sf ${hostDist} ../host/dist
        cp ${../app/host/package.json} ../host/package.json
        # Use the real host server
        cp -r ${../app/host/server}/. ../host/server/

        # Create placeholder dirs for other Tauri bundle resources
        mkdir -p resources/node resources/control resources/harness resources/engine-bundle

        # Provide a Node.js binary for the host server
        cp ${nodejs}/bin/node resources/node/node

        sed -i 's|"../../host/dist"|"../host/dist"|' tauri.conf.json
        sed -i 's|"../../host/server"|"../host/server"|' tauri.conf.json
        sed -i 's|"../../host/package.json"|"../host/package.json"|' tauri.conf.json

        # Build for development (faster, no stripping)
        export CARGO_PROFILE_RELEASE_STRIP=false
        export CARGO_PROFILE_RELEASE_LTO=false
        cargo build --release
      '';

      installPhase = ''
        mkdir -p $out
        cp -r target/release $out/
      '';
    };

  in pkgs.stdenv.mkDerivation {
    pname = "strata-desktop";
    version = appVersion;
    src = tauriSrc;

    nativeBuildInputs = [ pkgs.makeWrapper ];

    installPhase = ''
      mkdir -p $out/bin

      if [[ ${pkgs.stdenv.system} == x86_64-linux || ${pkgs.stdenv.system} == aarch64-linux ]]; then
        # Linux: wrap the binary with all the GTK/WebKit libs on the path
        makeWrapper ${tauriSrc}/release/strata-desktop $out/bin/strata-desktop
      else
        # macOS: create .app bundle
        mkdir -p $out/Strata.app/Contents/MacOS
        cp ${tauriSrc}/release/strata-desktop $out/Strata.app/Contents/MacOS/Strata

        # Info.plist - use printf to avoid heredoc issues
        printf '%s\n' \
          '<?xml version="1.0" encoding="UTF-8"?>' \
          '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
          '<plist version="1.0">' \
          '<dict>' \
          '  <key>CFBundleName</key><string>Strata</string>' \
          '  <key>CFBundleIdentifier</key><string>ai.strata.desktop</string>' \
          '  <key>CFBundleVersion</key><string>${appVersion}</string>' \
          '  <key>CFBundleShortVersionString</key><string>${appVersion}</string>' \
          '  <key>CFBundleExecutable</key><string>Strata</string>' \
          '  <key>CFBundlePackageType</key><string>APPL</string>' \
          '  <key>CFBundleIconFile</key><string>Icon</string>' \
          '</dict>' \
          '</plist>' \
          > $out/Strata.app/Contents/Info.plist
      fi
    '';

    meta = with lib; {
      description = "Strata desktop app (Tauri)";
      platforms = platforms.unix;
    };
  };

  # -- Engine builder -------------------------------------------------------
  # mkEngine { backend, cudaArches, geometry, ... } → derivation
  #   backend    = "cuda" | "rocm" | "cpu"
  #   cudaArches = [ "60" "75" ]  → -DCMAKE_CUDA_ARCHITECTURES=60;75
  #   geometry   = "flash_next" (default) | "q4_lite" | "q4_mid" | "q4_big" | "q4_deep"
  #   geometryFile = a header outside the tree → -DSTRATA_GEOMETRY_FILE=<path>
  #   experimentalSm60 = false for a non-flash shape: qsa_pattn.cu hardcodes
  #                      flash-next when STRATA_EXPERIMENTAL_SM60 is on.
  # Arch defaults come from the package arguments above, never from a
  # hardcoded GPU generation here.
  mkEngine =
    { backend
    , cudaArches ? targetArches
    , hipArches ? targetHipArches
    , geometry ? "flash_next"
    , geometryFile ? null
    , experimentalSm60 ? (backend == "cuda" && hasBelowSm75 cudaArches)
    , extraCmakeFlags ? [ ]
    }:
    let
      isCuda = backend == "cuda";
      isRocm = backend == "rocm";

      # nixpkgs keeps the host compiler nvcc accepts in cudaPackages.
      stdenv = if isCuda then cudaPackages.backendStdenv else pkgs.stdenv;

      cmakeFlags = [
        "-DSTRATA_BUILD_TESTS=OFF"
        "-DSTRATA_ENABLE_SYCL=OFF"
        "-DSTRATA_BUILD_SPLIT=OFF"
      ]
      ++ lib.optionals isCuda ([
        "-DSTRATA_ENABLE_CUDA=ON"
        "-DCMAKE_CUDA_ARCHITECTURES=${lib.concatStringsSep ";" cudaArches}"
      ] ++ lib.optionals experimentalSm60 [
        # Pascal/Volta (sm_60/70, e.g. Tesla P100) is refused by the CUDA backend
        # unless this is set; see cmake/backends/cuda.cmake.
        "-DSTRATA_EXPERIMENTAL_SM60=ON"
      ])
      ++ lib.optionals isRocm ([
        "-DSTRATA_ENABLE_HIP=ON"
        "-DCMAKE_HIP_ARCHITECTURES=${lib.concatStringsSep ";" hipArches}"
      ])
      ++ lib.optionals (geometry != "flash_next" || geometryFile != null) [
        (if geometryFile != null then "-DSTRATA_GEOMETRY_FILE=${geometryFile}"
         else "-DSTRATA_GEOMETRY=${geometry}")
      ]
      ++ extraCmakeFlags;

      pname = "strata-engine";

    in
    stdenv.mkDerivation (rec {
      pname = "strata-engine";
      version = engineVersion;
      src = ../engine;

      nativeBuildInputs = [
        pkgs.cmake
        pkgs.ninja
        pkgs.makeWrapper
      ] ++ lib.optionals isCuda [ cudaPackages.cuda_nvcc ];

      buildInputs =
        lib.optionals isCuda [
          cudaPackages.cudatoolkit
          cudaPackages.libcublas
        ]
        ++ lib.optionals isRocm [
          rocmPackages.rocm-runtime
          rocmPackages.clr
          rocmPackages.rocblas
          rocmPackages.miopen
        ];

      inherit cmakeFlags;

      # Environment variables the build scripts expect
      env = lib.optionalAttrs isCuda {
        CUDA_HOME = "${cudaRoot}";
        CUDA_PATH = "${cudaRoot}";
        CUDAHOSTCXX = "${stdenv.cc}/bin/g++";
      } // lib.optionalAttrs isRocm {
        ROCM_PATH = "${rocmPackages.rocm-runtime}";
        HIP_PATH = "${rocmPackages.clr}";
      };

      installPhase = ''
        mkdir -p $out/bin

        # GPU engine (strata) — only built when a backend is on
        ${lib.optionalString (isCuda || isRocm) ''
          cp strata $out/bin/
          [ -f libstrata_kq.so ] && cp libstrata_kq.so $out/bin/ || true
        ''}

        # CPU-only CLI tools (built in every configuration)
        cp strata-gguf $out/bin/
        cp strata-dequant $out/bin/
        cp strata-plan $out/bin/
      '';

      meta = with lib; {
        description = "Strata engine — ${backend} backend, ${geometry} geometry";
        platforms = platforms.linux;
      };
    });

  # -- Vision encoder builder ------------------------------------------------
  # mkVision { backend, cudaArches, hipArches } → bin/strata-vision (or strata-vision-hip).
  # tools/vision is its own CMake project; its GPU backend must match the engine's.
  mkVision =
    { backend ? "cuda"
    , cudaArches ? targetArches
    , hipArches ? targetHipArches
    , extraCmakeFlags ? [ ]
    }:
    let
      isCuda = backend == "cuda";
      isRocm = backend == "rocm";

      stdenv = if isCuda then cudaPackages.backendStdenv else pkgs.stdenv;
      exe = if isRocm then "strata-vision-hip" else "strata-vision";

      cmakeFlags = [
        "-DSTRATA_PORTABLE=OFF"
      ] ++ lib.optionals isCuda [
        "-DSTRATA_VISION_CUDA=ON"
        "-DCMAKE_CUDA_ARCHITECTURES=${lib.concatStringsSep ";" cudaArches}"
      ] ++ lib.optionals isRocm [
        "-DSTRATA_VISION_HIP=ON"
        "-DSTRATA_VISION_HIP_ARCHS=${lib.concatStringsSep ";" hipArches}"
      ] ++ extraCmakeFlags;
    in
    stdenv.mkDerivation {
      pname = "strata-vision";
      version = engineVersion;
      src = ../terminal/tools/vision;

      nativeBuildInputs = [
        pkgs.cmake
        pkgs.ninja
      ] ++ lib.optionals isCuda [ cudaPackages.cuda_nvcc ];

      buildInputs = lib.optionals isCuda [
        cudaPackages.cudatoolkit
        cudaPackages.libcublas
      ];

      inherit cmakeFlags;

      env = lib.optionalAttrs isCuda {
        CUDA_HOME = "${cudaRoot}";
        CUDA_PATH = "${cudaRoot}";
        CUDAHOSTCXX = "${stdenv.cc}/bin/g++";
      };

      buildPhase = ''
        runHook preBuild
        cmake --build . --target strata-vision
        runHook postBuild
      '';

      installPhase = ''
        mkdir -p $out/bin
        cp bin/${exe} $out/bin/
      '';

      meta = with lib; {
        description = "Strata image encoder — ${backend} backend";
        platforms = platforms.linux;
      };
    };

  # -- Python serve environment ---------------------------------------------
  # Python and every wheel come from appPythonEnv (uv2nix lock). The engine is
  # built by Nix below, so nothing here downloads, pip-installs or compiles.
  servePkg = pkgs.stdenv.mkDerivation (rec {
    pname = "strata";
    version = appVersion;
    src = ../.;
    mainProgram = "${pname}";

    nativeBuildInputs = [ appPythonEnv pkgs.makeWrapper ];

    installPhase = ''
      export HOME=$TMPDIR

      mkdir -p $out/bin $out/bin/${pname}-env $out/share/${pname}
      for f in ${appPythonEnv}/bin/*; do
        ln -s "$f" "$out/bin/${pname}-env/"
      done

      # The CLI, the server and setup.py share one source layout.
      for d in serve strata_cli strata_control tools data; do
        cp -r ${../terminal}/$d $out/share/${pname}/$d
      done
      for f in strata.py setup.py requirements.txt; do
        cp -f ${../terminal}/$f $out/share/${pname}/$f
      done
      chmod -R u+w $out/share/${pname}

      cat > $out/bin/${pname} <<'LAUNCHER'
      #!@BASH@
      export PYTHONPATH=@OUT@/share/@NAME@
      exec @OUT@/bin/@NAME@-env/python3 @OUT@/share/@NAME@/strata.py "$@"
      LAUNCHER
      sed -i 's|@BASH@|@BASHVAL@|' $out/bin/${pname}
      sed -i "s|@BASHVAL@|${pkgs.bash}/bin/bash|" $out/bin/${pname}
      sed -i "s|@OUT@|$out|g" $out/bin/${pname}
      sed -i "s|@NAME@|${pname}|g" $out/bin/${pname}
      chmod +x $out/bin/${pname}
    '';

    meta = with lib; {
      description = "Strata - Python server environment (uv2nix locked)";
      platforms = platforms.all;
    };
  });

  # -- Qwen4 engine as a component ------------------------------------------
  # A shape engine compiled by Nix, laid out where strata_control/shape_engine.py
  # looks for it. The manifest is generated from the build inputs and hashed in
  # the same derivation, so a start never downloads or builds an engine.
  q4Shape = "q4_lite";
  qwen4Engine = mkEngine {
    inherit backend;
    geometry = q4Shape;
  };

  engineComponent =
    let
      componentId = "strata-" + lib.replaceStrings [ "_" ] [ "-" ] q4Shape;
      toolkitVersion = cudaPackages.cudaMajorMinorVersion or "";
      buildId = "nix-${manifestBackend}" + lib.optionalString isCuda toolkitVersion + "-${q4Shape}";
      packageDir = "${engineVersion}-${platformName}-${manifestBackend}";
    in
    pkgs.runCommand "strata-q4-lite-component" { } ''
      dir=$out/shapes/${q4Shape}/engine/${packageDir}
      mkdir -p "$dir"
      cp ${qwen4Engine}/bin/strata "$dir/strata"
      sha=$(sha256sum "$dir/strata" | cut -d' ' -f1)
      bytes=$(stat -c%s "$dir/strata")
      cat > "$dir/engine-component.json" <<EOF
      {"schema_version":2,"id":"${componentId}","name":"${componentId}","shape":"${q4Shape}",
       "version":"${engineVersion}","platform":"${platformName}","backend":"${manifestBackend}","archs":${builtins.toJSON manifestArches},
       "build_id":"${buildId}","min_driver":{},"min_runtime":"${engineVersion}",
       "entrypoint":"strata","files":[{"path":"strata","sha256":"$sha","bytes":$bytes}],
       "signature":null}
      EOF
    '';

  # -- Presets --------------------------------------------------------------
  engine-cpu = mkEngine { backend = "cpu"; };
  engine-cuda = mkEngine { backend = "cuda"; };
  engine-rocm = mkEngine { backend = "rocm"; };

  vision-cpu = mkVision { backend = "cpu"; };
  vision-cuda = mkVision { backend = "cuda"; };

in

# Default: Desktop app (Tauri) for `nix run`
# mkEngine / mkVision are callable builders, not packages (see flake.nix).
{
  default = desktopPkg;
  inherit desktopPkg servePkg engineComponent engine-cpu engine-cuda engine-rocm
          vision-cpu vision-cuda mkEngine mkVision;
}
