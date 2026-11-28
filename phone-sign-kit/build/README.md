# iPhone Watch signer build

This personal SideStore derivative adds a file picker and a signer for standalone watchOS app bundles. It uses the SideStore session on the iPhone. The build only needs a macOS host with Xcode 26.5, Rust with rustup, Homebrew, Python 3.10 or later and network access to the published dependencies.

## Build from the overlay

From the checkout containing `phone-sign-kit`, run the following on macOS.

```bash
export DEVELOPER_DIR=/Applications/Xcode_26.5.app/Contents/Developer
export WATCH_BUILD_DIR="$(mktemp -d)"
bash phone-sign-kit/build/build.sh prepare
bash phone-sign-kit/build/build.sh native
bash phone-sign-kit/build/build.sh app
(cd "$WATCH_BUILD_DIR/dist" && shasum -a 256 -c SHA256SUMS.txt)
```

The build fetches the corresponding-source archive from the Fairway prerelease at tag `v0.4.0-watch-refresh`, commit `6624f002a8315d96eb059382bd7aea0340b478df`. Its required SHA-256 is `6a8f96873d49b05633ca607d910d96ac26f2a3a95e7dda12bb3bdb5ab87101f4`. That archive includes the five Fairway modifications, both submodules and the native bridge. The underlying SideStore revision is `d97ec133719d79916675bdaf722b82a8d091d545`, SideSign is `752d1ef602aa792a432ffa1e71646dc1ecf7363c`, minimuxer is `12be70dc2627307a16bfd2dc7a009080d5bec909`, and idevice is `3e55c8486b2057e40c1f74aaaa1155c82341cf76`. [Fairway release](https://github.com/9andmoai/Fairway/releases/tag/v0.4.0-watch-refresh)

For tests the script rebuilds the unsigned Jarvis watchOS device bundle from commit `727c1bcef645d6d85099466ef39b3858f0fa5e8f` with its public example configuration. Alternatively set `JARVIS_WATCH_TEST_ZIP` to the absolute path of the existing device ZIP. Offline signing tests use temporary test identities. [Jarvis fixture project](https://github.com/zong1235585/jarvis-watch/tree/727c1bcef645d6d85099466ef39b3858f0fa5e8f)

## Rebuild from corresponding source

The distributed source ZIP contains the complete modified SideStore project, Fairway’s original packaging and tests under `PersonalBuild`, and these standalone-signing additions under `phone-sign-kit`. On a clean macOS build host, set `DEVELOPER_DIR` as above and run the following.

```bash
export WATCH_BUILD_DIR="$(mktemp -d)"
unzip -q SideStore-Watch-Signer-source.zip -d "$WATCH_BUILD_DIR/source"
bash "$WATCH_BUILD_DIR/source/phone-sign-kit/build/build.sh" rebuild
```

The IPA, matching source and SHA-256 manifest appear in `$WATCH_BUILD_DIR/dist`. The app and its extension carry ad hoc signatures preserving their entitlements so they can be provisioned for a personal device. The build logs are in `$WATCH_BUILD_DIR/logs`.

The new code and build scripts are distributed under AGPL-3.0-or-later. The archive preserves upstream license notices including the AGPL text at `SideStore/LICENSE`, the Fairway provenance at `PersonalBuild/SOURCE.md`, and licenses in the component directories. Distribute the complete source archive alongside the IPA.
