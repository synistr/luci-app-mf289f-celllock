# Build and release

## Local checks

Use Linux on aarch64 or x86_64 with Bash, GNU Make, a C compiler, curl, tar, OpenSSL, Git, Node and Docker. Run from the repository root.

```sh
scripts/tools.sh
bash tests/discovery.sh
bash tests/backend.sh
node --check htdocs/luci-static/resources/view/network/mf289f-celllock.js
tests/feed.sh
tests/openwrt.sh
```

The tools script verifies pinned SHA-256 digests before installing apk-tools and building LuCI’s translation compiler. The standalone build uses the same package metadata, install rules and lifecycle hooks as the SDK recipe. To create just an APK, use `scripts/build.sh`. With no signing key this output is unsigned.

`tests/feed.sh` builds an isolated loopback feed under `dist/feed/` and deletes its disposable private key. This replaces any previous local feed output. The installer in `dist/release.md` is for the test container only. Do not install a test key on a router.

The discovery tests use a synthetic USB tree to exercise renumbering, device selection, port contention and mixed AT replies. The backend tests capture the exact MF289F NAS request bytes in a temporary file and exercise recovery with a simulated modem. The OpenWrt integration test downloads a checksum-pinned OpenWrt 25.12.6 root filesystem and resolves dependencies from the OpenWrt indexes. It runs the installer, UCI, rpcd, procd and the CLI in a Docker container with external networking disabled. An extra feed signed with an unknown key makes `apk update` fail, as on routers with an untrusted third-party feed. The test also covers saved cells and checks the shareable report for private data. No router or physical modem is needed.

With Playwright for Python and Chromium installed, run `python3 tests/view.py` for the English and German views and mobile layout. Use `--screenshots` to refresh the illustrations with simulated status data.

For an SDK build, copy this directory to `package/luci-app-mf289f-celllock` in the [OpenWrt 25.12.6 SDK](https://downloads.openwrt.org/releases/25.12.6/targets/ipq40xx/generic/). Prepare the LuCI and packages feeds, select the app as a module and run `make package/luci-app-mf289f-celllock/compile V=s`.

## Release setup

The release workflow targets `synistr/luci-app-mf289f-celllock`. The [Pages workflow](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages) expects GitHub Actions as the Pages source. Use the `github-pages` environment for releases. Restrict its deployment rules to trusted version tags and protect tag creation.

Create a dedicated RSA key once in secure storage outside the checkout. Back it up securely. The following example refuses to replace an existing key.

```sh
(
  set -eu
  umask 077
  mkdir "$HOME/mf289f-feed-signing"
  cd "$HOME/mf289f-feed-signing"
  openssl genrsa -out feed.key 3072
  openssl pkey -in feed.key -pubout -out feed.pem
  sha256sum feed.pem
)
```

Store the private PEM in the environment secret `FEED_SIGNING_KEY` and the printed public PEM SHA-256 in the environment variable `FEED_KEY_SHA256`. Keep the same signing key for future updates.

Review the changes, run the checks above and increment `PKG_VERSION` or `PKG_RELEASE` in the package definition. A tag matching the entire APK version, such as `v0.2.0-r1`, triggers verification and publication. Branch and pull request runs use a disposable test key.

For a local release rehearsal, set `SIGNING_KEY` to the path of the release key and `FEED_KEY_SHA256` to its public PEM digest. Use `tests/feed.sh` for a disposable test key instead. Run `RELEASE_TAG=v0.2.0-r1 scripts/feed.sh` using the current package version. This only generates files. Publishing requires the GitHub workflow.

[apk mkndx](https://man.archlinux.org/man/apk-mkndx.8.en) creates the signed index next to the signed, versioned APK. The feed also contains the public key, installer and checksums. The release includes the install command with a pinned installer hash. If the installer changes, the build prints the new command and stops until it matches the README. A key change requires a new trusted bootstrap for existing users. To roll back a bad release, ship the last known working code with a higher package revision.
