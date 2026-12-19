{
  description = "AWS CDK CLI (AWS's published npm bundle) packaged for Nix";

  # Consumers can set `inputs.aws-cdk-cli.inputs.nixpkgs.follows` to
  # build `packages` against their own nixpkgs, or use the overlay.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      # The tarball is architecture-independent; these are the systems CI
      # builds (.github/workflows/build.yml). Windows works through WSL2
      # (x86_64-linux); nixpkgs has dropped x86_64-darwin.
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAllSystems (pkgs: {
        aws-cdk-cli = pkgs.callPackage ./package.nix { };
        default = self.packages.${pkgs.stdenv.hostPlatform.system}.aws-cdk-cli;
      });

      # `nix flake check` builds the package for the current system.
      checks = nixpkgs.lib.genAttrs systems (system: {
        inherit (self.packages.${system}) aws-cdk-cli;
      });

      overlays.default = final: _prev: {
        aws-cdk-cli = final.callPackage ./package.nix { };
      };

      apps = forAllSystems (pkgs: {
        default = {
          type = "app";
          program = nixpkgs.lib.getExe self.packages.${pkgs.stdenv.hostPlatform.system}.default;
          meta.description = "Run the AWS CDK CLI";
        };
      });

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShellNoCC {
          packages = with pkgs; [
            # lint
            actionlint
            deadnix
            nixfmt
            shellcheck
            statix
            # tasks
            just
            # .github/update-sources.sh, .github/check-node-lts.sh
            cosign
            curl
            jq
          ];
        };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
    };
}
