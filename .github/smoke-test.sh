#!/usr/bin/env bash
# End-to-end smoke test: generate real CDK apps with the built CLI, install
# their dependencies from PyPI and npm, and `cdk synth` them. The Nix build
# can't do this (no network in the sandbox), so CI runs it after building.
#
#   python      no node anywhere on PATH: proves the JSII_NODE fallback runs
#               jsii on the CLI's own Node.
#   typescript  the user's Node (nixpkgs' default `nodejs`, deliberately a
#               different major from the CLI's) on PATH: proves the app runs
#               on the user's Node.
#
# Every command runs under `env -i` with an explicit PATH, so whatever the
# host has installed (CI runners ship node and python) can't leak in.
# Usage: smoke-test.sh [aws-cdk-cli store path]   (default: builds .#default)
# Needs: nix (tools come from the flake's locked nixpkgs), network.
set -euo pipefail
shopt -s inherit_errexit

cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.."

die() {
  echo "smoke-test: $*" >&2
  exit 1
}

# The store path of a nixpkgs package (from the flake's lock), main output
# only: multi-output packages would otherwise also print man, dev, ...
pkg() { # attr
  nix build --no-link --print-out-paths --inputs-from . "nixpkgs#$1^out"
}

cdk_pkg=${1:-$(nix build --no-link --print-out-paths .#default)}
cdk=$cdk_pkg/bin/cdk
[[ -x "$cdk" ]] || die "no cdk in $cdk_pkg"

# The base every PATH starts from: coreutils, and `sh` (npm runs install
# scripts with it). Neither brings a node.
base=$(pkg coreutils)/bin:$(pkg bash)/bin
python=$(pkg python3)/bin
node=$(pkg nodejs)/bin
cacert=$(pkg cacert)/etc/ssl/certs/ca-bundle.crt
for dir in ${base//:/ } "$python" "$node"; do
  [[ -d "$dir" ]] || die "missing tool directory $dir"
done
[[ -f "$cacert" ]] || die "missing CA bundle $cacert"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/home"

run() { # dir path command...
  local dir=$1 path=$2
  shift 2
  (cd "$dir" && env -i \
    HOME="$work/home" \
    PATH="$path" \
    SSL_CERT_FILE="$cacert" \
    NIX_SSL_CERT_FILE="$cacert" \
    CDK_DISABLE_CLI_TELEMETRY=1 \
    "$@")
}

check_synth() { # dir
  local templates
  [[ -f "$1/cdk.out/manifest.json" ]] || die "$1: cdk synth wrote no cdk.out/manifest.json"
  shopt -s nullglob
  templates=("$1"/cdk.out/*.template.json)
  shopt -u nullglob
  ((${#templates[@]} > 0)) || die "$1: cdk synth wrote no template"
  echo "smoke-test: $(basename "$1"): synthesized ${templates[*]##*/}"
}

on_path() { # command path
  local dir
  local -a dirs
  IFS=: read -ra dirs <<<"$2"
  for dir in "${dirs[@]}"; do
    [[ -x "$dir/$1" ]] && return 0
  done
  return 1
}

# Python, with no node on PATH at all.
app=$work/python
mkdir "$app"
run "$app" "$base" "$cdk" init app --language python --generate-only
"$python/python3" -m venv "$app/.venv"
venv_path=$app/.venv/bin:$base
run "$app" "$venv_path" pip install --quiet --disable-pip-version-check -r requirements.txt
! on_path node "$venv_path" ||
  die "python: node is on PATH, so the JSII_NODE fallback isn't exercised"
run "$app" "$venv_path" "$cdk" synth --quiet
check_synth "$app"

# TypeScript, with the user's Node on PATH.
app=$work/typescript
mkdir "$app"
user_path=$node:$base
run "$app" "$user_path" "$cdk" init app --language typescript --generate-only
run "$app" "$user_path" npm install --no-audit --no-fund --loglevel=error
run "$app" "$user_path" "$cdk" synth --quiet
check_synth "$app"
