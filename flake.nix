{
  description = "Nix environment for Strata";
  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";
  };
  outputs = inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
      perSystem = { system, pkgs, ... }:
        let
          # Default: Desktop app (Tauri) for `nix run`
          pkg = pkgs.callPackage ./nix/package.nix { };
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
            packages = [ pkg.servePkg ];
            inputsFrom = [ pkg.servePkg ];
            # The engine and the server launcher are both named `strata`, so
            # expose the engine through an env var instead of PATH.
            shellHook = ''
              export STRATA_ENGINE="${pkg.engine-cuda}/bin/strata"
            '';
          };
        };
    };
}
