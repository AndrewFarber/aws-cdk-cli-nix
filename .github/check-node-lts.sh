#!/usr/bin/env bash
# Fail when the active Node.js LTS has moved past the Node major the package
# runs on. AWS builds, tests and releases the CLI on `lts/*`, so package.nix
# should follow it; this is the reminder to bump `nodejs-slim_<major>` there.
# Needs: curl, jq, nix.
set -euo pipefail
shopt -s inherit_errexit

cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.."

die() {
  echo "check-node-lts: $*" >&2
  exit 1
}

index=https://nodejs.org/dist/index.json
lts=$(curl -fsSL --proto '=https' --tlsv1.2 "$index" |
  jq -r '[.[] | select(.lts != false)][0].version // empty') || die "could not read $index"
[[ "$lts" =~ ^v([0-9]+)\. ]] || die "unexpected LTS version in $index: $lts"
lts_major=${BASH_REMATCH[1]}

system=$(nix eval --raw --impure --expr builtins.currentSystem)
ours=$(nix eval --raw ".#packages.$system.default.passthru.nodejs.version")
ours_major=${ours%%.*}

if ((lts_major > ours_major)); then
  die "active Node LTS is $lts, package.nix runs Node $ours: switch to nodejs-slim_$lts_major"
fi
echo "Node $ours matches the active LTS ($lts)"
