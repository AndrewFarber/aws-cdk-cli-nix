# Repackages the AWS CDK CLI from AWS's published npm tarball (`aws-cdk`) for
# Nix. The tarball is already a self-contained bundle (no npm dependencies,
# no native addons), so nothing is built: it is unpacked, patched for the
# read-only store, and run with a pinned Node.js that stays off the user's PATH.
# Version and checksum live in sources.json, bumped by .github/workflows/update.yml.
{
  lib,
  stdenvNoCC,
  fetchurl,
  makeWrapper,
  versionCheckHook,

  # AWS builds, tests and releases the CLI on `lts/*` (the active Node LTS);
  # `engines` (>= 22) is only the oldest it still supports. The update
  # workflow fails when the active LTS moves past this major.
  nodejs-slim_26,
}:

let
  source = lib.importJSON ./sources.json;
  nodejs = nodejs-slim_26;
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "aws-cdk-cli";
  inherit (source) version;

  # Unpacks into ./package, which becomes the source root.
  src = fetchurl {
    inherit (source) url;
    hash = "sha512:${source.sha512}";
  };

  # `cdk init` copies template files out of the install directory with
  # fs-extra's copy(), which keeps their mode. From the read-only store they
  # arrive as 0444, and the next step (rewriting package.json and friends)
  # fails with EACCES. Give the owner write access back after each copy.
  # The bundler renames `fs` per release (fs45, ...), so match any fsNN, and
  # fail the build if the call site moved rather than ship a broken `cdk init`.
  postPatch = ''
    copy='await (fs[0-9]+)\.copy\(fromFile, toFile\);'
    matches=$(grep -cE "^ *$copy\$" lib/index.js || true)
    if [[ "$matches" != 1 ]]; then
      echo "cdk init template copy: expected 1 call site in lib/index.js, found $matches" >&2
      exit 1
    fi
    sed -E -i "s/^( *)$copy\$/&\n\1await \2.chmod(toFile, (await \2.stat(toFile)).mode | 0o200);/" lib/index.js
  '';

  dontConfigure = true;
  dontBuild = true;

  # A shell wrapper, not makeBinaryWrapper: the JSII_NODE fallback below is
  # conditional on the user's PATH, which a binary wrapper can't express.
  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall

    mkdir -p $out/lib
    cp -r . $out/lib/aws-cdk

    # Run the CLI with our Node by absolute path instead of bin/cdk's
    # `#!/usr/bin/env node`, and leave PATH alone: the user's own node/npx
    # (which CDK apps and jsii run) must not be shadowed.
    #
    # Python, Go, Java and .NET apps run aws-cdk-lib through jsii, which
    # starts `$JSII_NODE`, else `node` from PATH, and fails with an obscure
    # error when there is none. The app inherits this wrapper's environment,
    # so point jsii at our Node, but only as a fallback: when the user has
    # their own node (or sets JSII_NODE), theirs is used, the same Node that
    # `pytest` / `python app.py` get when run without `cdk`.
    #
    # The CLI lives read-only in the store, so the npm version check
    # ("Upgrade recommended (npm install -g aws-cdk)") can't help; turn it
    # off by default. Users can still override it.
    #
    # Offline, the failed notices fetch makes the bundle call url.parse(),
    # and Node 26 prints a DEP0169 deprecation warning on every command.
    # Hide that one warning with a node flag, not NODE_OPTIONS, so it applies
    # to the CLI process only and never leaks into the user's app.
    makeWrapper ${lib.getExe nodejs} $out/bin/cdk \
      --add-flags --disable-warning=DEP0169 \
      --add-flags $out/lib/aws-cdk/bin/cdk \
      --set-default CDK_DISABLE_VERSION_CHECK 1 \
      --run 'if [ -z "''${JSII_NODE-}" ] && ! command -v node >/dev/null 2>&1; then export JSII_NODE=${lib.getExe nodejs}; fi'

    runHook postInstall
  '';

  # The init templates carry `#!/usr/bin/env node` / `python` shebangs that
  # end up in users' projects; rewriting them to store paths would break
  # those projects. bin/cdk is never executed directly (see the wrapper).
  dontPatchShebangs = true;

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];

  # Regression test for the postPatch above: `cdk init` from the store must
  # leave only writable files behind. --generate-only skips git and npm.
  installCheckPhase = ''
    runHook preInstallCheck

    export HOME=$TMPDIR/home CDK_DISABLE_CLI_TELEMETRY=1
    mkdir -p "$HOME" "$TMPDIR/init-check"
    pushd "$TMPDIR/init-check"
    # The sandbox is offline, so this also exercises the DEP0169 path. The
    # log goes outside the project: `cdk init` wants an empty directory.
    $out/bin/cdk init app --language typescript --generate-only 2>"$TMPDIR/init.log" ||
      { cat "$TMPDIR/init.log" >&2; exit 1; }
    cat "$TMPDIR/init.log" >&2
    if grep -q DEP0169 "$TMPDIR/init.log"; then
      echo "the DEP0169 deprecation warning is not hidden" >&2
      exit 1
    fi
    [[ -f package.json ]] || { echo "cdk init wrote no package.json" >&2; exit 1; }
    readonly_files=$(find . -type f ! -perm -u+w)
    if [[ -n "$readonly_files" ]]; then
      echo "cdk init left read-only files:" >&2
      echo "$readonly_files" >&2
      exit 1
    fi
    popd

    # The JSII_NODE fallback, as the app run by `cdk synth` sees it. The
    # app writes no cloud assembly, so synth itself fails; only the recorded
    # value matters. The build sandbox has no node on PATH.
    mkdir -p "$TMPDIR/jsii-check/bin"
    pushd "$TMPDIR/jsii-check"
    jsii_node_seen() {
      rm -f seen
      $out/bin/cdk synth --app 'printenv JSII_NODE >seen; true' >/dev/null 2>&1 || true
      [[ -e seen ]] || { echo "cdk synth did not run the app" >&2; exit 1; }
      cat seen
    }
    expect_jsii_node() { # case expected actual
      if [[ "$3" != "$2" ]]; then
        echo "JSII_NODE with $1: expected '$2', got '$3'" >&2
        exit 1
      fi
    }
    # Capture via plain assignments: a failing $(...) used as an argument
    # would not stop the build, and the empty expected value below would
    # then match.
    seen=$(jsii_node_seen) || exit 1
    expect_jsii_node "no node on PATH" ${lib.getExe nodejs} "$seen"
    seen=$(JSII_NODE=/custom/node jsii_node_seen) || exit 1
    expect_jsii_node "JSII_NODE set by the user" /custom/node "$seen"
    printf '#!/bin/sh\n' >bin/node
    chmod +x bin/node
    seen=$(PATH=$PWD/bin:$PATH jsii_node_seen) || exit 1
    expect_jsii_node "node on PATH" "" "$seen"

    # `cdk bootstrap` finds its default template next to the nearest
    # package.json above its code. That holds for the npm bundle; check it
    # stays true, so nobody needs a `--template` workaround.
    $out/bin/cdk bootstrap --show-template >bootstrap.yaml
    grep -q '^Description: This stack includes resources needed to deploy AWS CDK apps' bootstrap.yaml ||
      { echo "cdk bootstrap --show-template printed no bootstrap template" >&2; exit 1; }
    popd

    runHook postInstallCheck
  '';

  passthru = { inherit nodejs; };

  meta = {
    description = "AWS CDK Toolkit (cdk), from AWS's published npm bundle";
    homepage = "https://github.com/aws/aws-cdk-cli";
    downloadPage = "https://www.npmjs.com/package/aws-cdk";
    changelog = "https://github.com/aws/aws-cdk-cli/releases/tag/aws-cdk@v${finalAttrs.version}";
    license = lib.licenses.asl20;
    # Bundled, minified JavaScript plus a prebuilt WebAssembly module
    # (lib/index_bg.wasm); none of it is built here.
    sourceProvenance = [ lib.sourceTypes.binaryBytecode ];
    # Pure JS: runs wherever the pinned Node does. The flake only exposes
    # (and CI only builds) the systems listed in flake.nix.
    inherit (nodejs.meta) platforms;
    mainProgram = "cdk";
  };
})
