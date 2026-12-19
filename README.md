# aws-cdk-cli-nix

[![build](https://github.com/AndrewFarber/aws-cdk-cli-nix/actions/workflows/build.yml/badge.svg)](https://github.com/AndrewFarber/aws-cdk-cli-nix/actions/workflows/build.yml)

Nix flake that packages the AWS CDK CLI (`cdk`) from the bundle AWS
publishes to npm (`aws-cdk`). The tarball is downloaded from
`registry.npmjs.org` at build time. This repo contains no redistributed
binaries.

Supports `x86_64-linux`, `aarch64-linux` and `aarch64-darwin`. On Windows,
use it inside WSL2 (`x86_64-linux`). The CLI is Apache-2.0-licensed
([source](https://github.com/aws/aws-cdk-cli)), but this package uses AWS's
prebuilt bundle.

> [!NOTE]
> This is an unofficial community packaging, not affiliated with or endorsed
> by Amazon Web Services.

## Try it

```sh
nix run github:AndrewFarber/aws-cdk-cli-nix -- --version
nix run github:AndrewFarber/aws-cdk-cli-nix -- init app --language typescript
```

## Use in a NixOS / Home Manager / nix-darwin flake

```nix
inputs.aws-cdk-cli.url = "github:AndrewFarber/aws-cdk-cli-nix";
inputs.aws-cdk-cli.inputs.nixpkgs.follows = "nixpkgs";  # optional

# then either
home.packages = [ inputs.aws-cdk-cli.packages.${pkgs.stdenv.hostPlatform.system}.default ];
# or
nixpkgs.overlays = [ inputs.aws-cdk-cli.overlays.default ];  # -> pkgs.aws-cdk-cli
```

The overlay **replaces** nixpkgs' own `aws-cdk-cli` (see below) with this
package.

`packages` is built against this flake's locked nixpkgs (`nixos-unstable`)
unless you set `follows`.

### How this differs from nixpkgs' `aws-cdk-cli`

nixpkgs already has `aws-cdk-cli`. It builds the whole `aws/aws-cdk-cli`
monorepo from source with yarn and installs it with its `node_modules`. This
flake instead takes the self-contained bundle AWS builds, tests and publishes
to npm (about 40 MB, no npm dependencies, no native code), checks its
provenance, and follows AWS's releases daily, not on the nixpkgs update
cadence. Both install the `cdk` command, so install only one of them.

## Node.js

The CLI runs on its own Node.js, which is kept out of your `PATH`:

- **Version.** AWS builds, tests and releases the CLI on the active Node LTS
  (`lts/*`), currently Node 26, so the package uses nixpkgs'
  `nodejs-slim_26`. (`engines: >= 22` is only the oldest version AWS
  supports.) A daily check fails when the active LTS moves past it.
- **Hidden.** The `cdk` wrapper runs that Node by absolute path and does not
  change `PATH`, so your own `node`, `npm` and `npx` stay in charge.

What that means for your projects:

- `app` commands in `cdk.json` (`npx ts-node ...`, `python3 app.py`,
  `go run ...`, `mvn ...`) run with your `PATH` and your toolchain, as with
  any other install.
- An `app` that is a plain `.js` file is run by the CLI's own Node (upstream
  behaviour: it uses `process.execPath`).
- `cdk init` runs `git`, `npm` and the language toolchain from your `PATH`.

### Python, Go, Java and .NET apps

`aws-cdk-lib` is written in TypeScript. The other languages use generated
[jsii](https://aws.github.io/jsii/) bindings, which start a Node process
(`$JSII_NODE`, else `node` from `PATH`) and run the real construct code in
it. So every CDK app needs a Node, whatever its language.

The wrapper fills that in only as a fallback. When `cdk` starts your app:

| Your environment | jsii uses |
|---|---|
| `JSII_NODE` set | that |
| `node` on `PATH` | your `node`, the same one `pytest` gets |
| neither | the CLI's Node 26 (the wrapper sets `JSII_NODE`) |

So `cdk synth` and `cdk deploy` work without installing Node. Running the
app or its tests directly (`python app.py`, `pytest`, `go test`) doesn't go
through `cdk`, so those still need a `node` on your `PATH`.

## What the package changes

- **`cdk init` works from the read-only store.** Upstream copies template
  files with their mode, so from the Nix store they arrive read-only and
  `cdk init` fails with `EACCES` when it fills in `package.json`. The package
  patches the copy to give the owner write access, and the build runs
  `cdk init` to check that only writable files come out. The template
  shebangs (`#!/usr/bin/env node`, `python3`) are left unpatched, so
  generated projects carry no Nix store paths.
- **A Node for jsii when you have none.** See
  [Python, Go, Java and .NET apps](#python-go-java-and-net-apps).
- **No offline deprecation noise.** Without network access, the failed
  notices fetch makes Node 26 print a `DEP0169` (`url.parse()`) warning on
  every command. The wrapper passes `--disable-warning=DEP0169` to the CLI's
  Node. That's a command-line flag, not `NODE_OPTIONS`, so it doesn't reach
  your app, and every other warning still shows.
- **No version check.** The CLI's "Newer version available ... (npm install
  -g aws-cdk)" notice can't apply to a read-only store install. The wrapper
  sets `CDK_DISABLE_VERSION_CHECK=1`; set it to something else in your
  environment to override. Update through this flake instead.
- **Telemetry is left at upstream's default.** Disable it with
  `CDK_DISABLE_CLI_TELEMETRY=1` or `cdk cli-telemetry --disable`.

The CLI keeps its caches (version check, notices) in `~/.cdk/cache`, or
under `$CDK_HOME` if set; user settings live in `~/.cdk.json`.

## How it works

1. [`sources.json`](sources.json) pins the npm tarball by URL and SHA-512,
   and [`package.nix`](package.nix) fetches it with `fetchurl`.
2. `package.nix` unpacks it, applies the `cdk init` fix, and wraps
   `bin/cdk` with the pinned Node. Nothing is compiled.
3. The build then runs the CLI to check:
   - the version `cdk --version` reports;
   - that `cdk init app --language typescript --generate-only` leaves only
     writable files;
   - that the app `cdk` starts sees the right `JSII_NODE` in all three
     cases above;
   - that `cdk bootstrap --show-template` finds the bundled bootstrap
     template, so you don't need to pass `--template` yourself;
   - that offline runs don't print the `DEP0169` warning.
4. CI then runs [`.github/smoke-test.sh`](.github/smoke-test.sh) on every
   system, with network access the Nix sandbox doesn't have. It generates a
   Python app and a TypeScript app with `cdk init`, installs their
   dependencies from PyPI and npm, and runs `cdk synth`:
   - **Python** with no `node` anywhere on `PATH`, so jsii has to use the
     CLI's Node through the `JSII_NODE` fallback;
   - **TypeScript** with nixpkgs' default `nodejs` on `PATH`, a different
     major from the CLI's, so the app runs on the user's Node.

   Every command runs under `env -i` with an explicit `PATH`, so the tools
   preinstalled on CI runners can't leak in.

## Updates

`.github/workflows/update.yml` runs daily:

1. `.github/update-sources.sh` reads the registry's `latest` release of
   `aws-cdk`. For a new version it downloads the tarball and checks:
   - its SHA-512 against the registry's `integrity`;
   - its **SLSA provenance** with `cosign`. The Sigstore-signed statement must
     come from
     `https://github.com/aws/aws-cdk-cli/.github/workflows/release.yml@refs/heads/main`,
     name `pkg:npm/aws-cdk@<version>`, and carry this tarball's digest. A
     tarball published with a stolen npm token fails here;
   - the `name` and `version` in the tarball's own `package.json`.

   It refuses a version older than the one pinned, a pinned version whose
   checksum changed, URLs other than
   `https://registry.npmjs.org/aws-cdk/-/aws-cdk-<version>.tgz`, and a new
   major version (that needs a human).
2. If anything changed, the package is built and smoke-tested on all three
   systems (`build.yml`; aarch64-linux on `ubuntu-24.04-arm`, aarch64-darwin
   on `macos-latest`).
3. Only if the build passes, the new `sources.json` is committed to `main`.
   If `main` moved while the run was building, the commit is skipped (that
   combination was never built), and the next run starts over. The workflow
   only runs from `main`.

The same workflow runs `.github/check-node-lts.sh`, which fails when the
active Node LTS is newer than the Node major in `package.nix`. Switching
majors is a manual one-line change.

`.github/workflows/update-lock.yml` does the build-then-commit flow weekly
with `nix flake update nixpkgs` for `flake.lock`, which also brings Node.js
security releases.

To update locally instead: `just update` (CDK CLI) or `just update-lock`
(nixpkgs), then `just build`.

The workflows run with read-only tokens. Only the final commit jobs get
`contents: write`, and every action is pinned to a commit SHA (Dependabot
proposes bumps). Those commit jobs push straight to `main`, so branch
protection on `main` must allow `github-actions[bot]` to push.

## Development

```sh
git clone https://github.com/AndrewFarber/aws-cdk-cli-nix
cd aws-cdk-cli-nix
direnv allow   # or: nix develop
```

The dev shell provides `just`, the lint tools, and `curl`/`jq`/`cosign` for
the update scripts. The repo ships an `.envrc` (`use flake`), so with
[direnv](https://direnv.net) and nix-direnv the shell loads automatically on
`cd`. Without direnv, enter it with `nix develop` or prefix commands with
`nix develop -c` (e.g. `nix develop -c just update`).

`just` lists the recipes: `lint`, `fmt`, `check`, `build`, `smoke`, `run`,
`update`, `node-lts`, `update-lock`.

## Known limitations

- **The `cdk init` fix depends on upstream's bundle.** It patches one call
  site in `lib/index.js`. If a release moves it, the build fails on purpose
  rather than ship a broken `cdk init`, and the patch needs updating.
- **No native Windows or Intel macOS.** Nix doesn't run natively on Windows
  (use WSL2), and nixpkgs has dropped `x86_64-darwin`.
- **Only `latest` is followed.** The update script tracks npm's `latest`
  dist-tag on major version 2; pre-releases and older lines aren't packaged.
