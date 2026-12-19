#!/usr/bin/env bash
# Rewrite sources.json from the npm registry's `latest` release of `aws-cdk`.
# Trust chain: HTTPS (registry.npmjs.org) -> packument -> SHA-512 of the
# tarball -> SLSA provenance, signed through Sigstore, binding that SHA-512
# to AWS's release workflow in github.com/aws/aws-cdk-cli.
# The SHA-512 alone only proves "this is what npm served"; the provenance
# check is what rejects a tarball published with a stolen npm token, since
# that can't be signed as AWS's GitHub workflow. On top of that, this refuses
# version downgrades, a pinned version whose checksum changed, URLs outside
# the registry's aws-cdk tarball path, and a new major version (review first).
# Needs: curl, jq, cosign, sha512sum, base64, od, tar, GNU sort.
set -euo pipefail
shopt -s inherit_errexit

# Work from the repo root whatever the caller's cwd.
cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.."

package=aws-cdk
major=2
registry=https://registry.npmjs.org
# The Sigstore certificate identity of AWS's release job, and its issuer.
signer=https://github.com/aws/aws-cdk-cli/.github/workflows/release.yml@refs/heads/main
issuer=https://token.actions.githubusercontent.com
slsa=https://slsa.dev/provenance/v1

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

die() {
  echo "update-sources: $*" >&2
  exit 1
}

fetch() { # url file
  curl -fsSL --proto '=https' --tlsv1.2 "$1" -o "$2" || die "could not download $1"
}

# Query the current sources.json. A missing file means a fresh start; an
# unreadable one is an error, so it can't silently skip the downgrade check.
pinned() {
  [[ -e sources.json ]] || return 0
  jq "$@" sources.json || die "cannot read sources.json"
}

fetch "$registry/$package/latest" "$work/latest.json"

# SC2016: the single-quoted $vars are jq variables.
# shellcheck disable=SC2016
latest=$(jq -r --arg name "$package" '
  select(.name == $name)
  | select(.version | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+$"))
  | "\(.version) \(.dist.tarball) \(.dist.integrity)"
' "$work/latest.json") || die "unexpected packument layout"
[[ -n "$latest" ]] || die "no usable release in $registry/$package/latest"
read -r version url integrity <<<"$latest"

[[ "${version%%.*}" == "$major" ]] ||
  die "latest is $version, a new major version: review it and bump \$major"
[[ "$url" == "$registry/$package/-/$package-$version.tgz" ]] ||
  die "unexpected tarball URL for $version: $url"
[[ "$integrity" =~ ^sha512-[A-Za-z0-9+/]{86}==$ ]] || die "bad integrity for $version: $integrity"
sha512=$(base64 -d <<<"${integrity#sha512-}" | od -An -v -tx1 | tr -d ' \n')
[[ "$sha512" =~ ^[0-9a-f]{128}$ ]] || die "could not decode integrity for $version"

current=$(pinned -r '.version // empty')
if [[ -n "$current" ]]; then
  newest=$(printf '%s\n%s\n' "$current" "$version" | sort -V | tail -1)
  [[ "$newest" == "$version" ]] || die "refusing downgrade: $current -> $version"
fi

if [[ "$current" == "$version" ]]; then
  # npm never lets a version be republished; if the checksum moved anyway,
  # stop and let a human look rather than follow it.
  pinned_sha512=$(pinned -r '.sha512 // empty')
  [[ "$pinned_sha512" == "$sha512" ]] ||
    die "checksum of the pinned $version changed upstream: $pinned_sha512 -> $sha512"
  exit 0
fi

# New release: download it once and check it end to end.
tarball=$work/$package-$version.tgz
fetch "$url" "$tarball"
echo "$sha512  $tarball" | sha512sum --check --quiet || die "$url does not match its SHA-512"

# Provenance: the Sigstore bundle npm stores for the SLSA statement.
# cosign checks the signature, the certificate identity, the transparency
# log entry, and that the statement's subject digest is this tarball.
fetch "$registry/-/npm/v1/attestations/$package@$version" "$work/attestations.json"
jq --arg type "$slsa" '[.attestations[] | select(.predicateType == $type)]
  | if length == 1 then .[0].bundle else error("expected 1 SLSA attestation, found \(length)") end' \
  "$work/attestations.json" >"$work/provenance.json" ||
  die "no SLSA provenance for $package@$version"
cosign verify-blob-attestation \
  --bundle "$work/provenance.json" \
  --type "$slsa" \
  --certificate-identity "$signer" \
  --certificate-oidc-issuer "$issuer" \
  "$tarball" >&2 ||
  die "$package@$version: provenance does not verify as $signer"
# cosign matches the digest, not the subject name; make sure the statement is
# about this package and version, not another tarball AWS also built.
subject=$(jq -r '.dsseEnvelope.payload | @base64d | fromjson | .subject
  | if length == 1 then .[0].name else error("expected 1 subject") end' "$work/provenance.json") ||
  die "unexpected provenance statement for $package@$version"
[[ "$subject" == "pkg:npm/$package@$version" ]] ||
  die "provenance is for $subject, not pkg:npm/$package@$version"

# The tarball itself must agree on what it is.
tar -xzOf "$tarball" package/package.json >"$work/package.json" || die "$url has no package/package.json"
[[ "$(jq -r '"\(.name) \(.version)"' "$work/package.json")" == "$package $version" ]] ||
  die "$url contains $(jq -r '"\(.name)@\(.version)"' "$work/package.json"), not $package@$version"

# Build into the work dir, so a failure leaves sources.json untouched.
jq -n --sort-keys --arg version "$version" --arg url "$url" --arg sha512 "$sha512" \
  '{$version, $url, $sha512}' >"$work/sources.json"
mv "$work/sources.json" sources.json
