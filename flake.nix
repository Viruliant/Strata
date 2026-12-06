{
  description = "Nix environment for Strata";
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";
  };
  outputs = inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [ "x86_64-linux" "aarch64-linux" "aarch64-darwin" ];
      perSystem = { system, pkgs, ... }:
        let
          # Default: Desktop app (Tauri) for `nix run`.
          #
          # To target Tesla P100 (sm_60). leave the list empty to use every CUDA
          # architecture advertised by nixpkgs. Pascal is not in that list, so
          # P100 and other pre-Turing users must keep an explicit override.
          # CUDA 13 dropped sm_60, so the P100 override also selects the CUDA
          # 12.9 package set; nix/package.nix itself stays hardware agnostic.
          pkg = pkgs.callPackage ./nix/package.nix {
#             gpuTargets = [ "60" ]; # targets Tesla P100 (sm_60)
#             cudaPackages = pkgs.cudaPackages_12_9;
          };
        in {
          _module.args.pkgs = import inputs.nixpkgs {
            inherit system;
            config.allowUnfree = true;
            config.cudaSupport = true;
          };
          # Package attributes are derivations; the callable builders and the
          # override functions callPackage adds are kept out of `packages`.
          packages = builtins.removeAttrs pkg [
            "mkEngine" "mkVision" "override" "overrideDerivation"
          ];
          devShells.default = pkgs.mkShell {
            # The engine is a Nix-built q4_lite component; no command in here
            # downloads, pip-installs or compiles one at runtime.
            packages = [ pkg.servePkg pkg.engineComponent pkgs.curl ];
            inputsFrom = [ pkg.servePkg ];
            shellHook = ''
              export STRATA_NIX=1
              export STRATA_COMPONENTS_DIR="${pkg.engineComponent}"
              export STRATA_CONTROL_INSTALL=1
              export STRATA_INSTALL_DIR="$PWD/nix/.strata-install"
              export STRATA_QWEN4_SHOW=1
              mkdir -p "$STRATA_INSTALL_DIR"
              ln -sf "$PWD/terminal/setup.py" "$STRATA_INSTALL_DIR/setup.py"
              export LD_LIBRARY_PATH=/run/opengl-driver/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
            '';
          };
        };
    };
}
