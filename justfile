# Tools come from the dev shell: `nix develop`, or prefix with `nix develop -c`.

# List available recipes
default:
    @just --list

# Check formatting, anti-patterns, dead code, shell scripts and workflows
lint:
    nixfmt --check $(git ls-files '*.nix')
    statix check .
    deadnix --fail .
    shellcheck $(git ls-files '*.sh')
    actionlint

# Format all Nix files
fmt:
    nixfmt $(git ls-files '*.nix')

# Evaluate the flake for every supported system
check:
    nix flake check --all-systems --no-build

# Build the package for this machine (creates ./result)
build:
    nix build -L

# Generate, install and synth real Python and TypeScript apps (needs network)
smoke:
    .github/smoke-test.sh

# Build and run the CLI
[positional-arguments]
run *args:
    nix run . -- "$@"

# Pull the newest aws-cdk release from npm and verify its provenance
update:
    .github/update-sources.sh
    git diff --stat sources.json

# Check the package's Node.js major against the active Node LTS
node-lts:
    .github/check-node-lts.sh

# Bump nixpkgs in flake.lock
update-lock:
    nix flake update nixpkgs
    git diff --stat flake.lock
