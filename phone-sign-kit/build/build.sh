#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail

kit=$(cd "$(dirname "$0")/.." && pwd)
job=${WATCH_BUILD_DIR:?Set WATCH_BUILD_DIR to an absolute temporary build directory}
[[ "$job" == /* ]] || { echo "WATCH_BUILD_DIR must be absolute" >&2; exit 1; }
stage="$job/source"
store="$stage/SideStore"
release="https://github.com/9andmoai/Fairway/releases/download/v0.4.0-watch-refresh"
archive="SideStore-Refresh-GroupFix-source.zip"
base_sha=6a8f96873d49b05633ca607d910d96ac26f2a3a95e7dda12bb3bdb5ab87101f4
fixture_rev=727c1bcef645d6d85099466ef39b3858f0fa5e8f

prepare() {
    mkdir -p "$job" "$job/logs" "$job/dist"
    mkdir "$stage"
    curl --fail --location --silent --show-error --retry 3 "$release/$archive" -o "$job/$archive"
    (cd "$job" && echo "$base_sha  $archive" | shasum -a 256 -c -)
    unzip -q "$job/$archive" -d "$stage"
    test -f "$store/NativeIDeviceSource/ffi/src/watch_install.rs"
}

native() {
    local rust="$store/NativeIDeviceSource"
    mkdir -p "$job/native"
    export CARGO_TARGET_DIR="$job/cargo-target"
    rustup target add aarch64-apple-ios
    (
        cd "$rust"
        cargo test --locked -p idevice-ffi --features companion_proxy,pair --lib watch_ 2>&1 |
            tee "$job/native/native-tests.log"
        grep -Eq 'test result: ok\. [1-9][0-9]* passed' "$job/native/native-tests.log"
        export IPHONEOS_DEPLOYMENT_TARGET=17.0
        BINDGEN_EXTRA_CLANG_ARGS="--sysroot=$(xcrun --sdk iphoneos --show-sdk-path)" \
            cargo build --locked -p idevice-ffi --release --target aarch64-apple-ios \
            --features companion_proxy,pair,obfuscate
        cp ffi/idevice.h swift/include/idevice.h
        xcodebuild -create-xcframework \
            -library "$CARGO_TARGET_DIR/aarch64-apple-ios/release/libidevice_ffi.a" \
            -headers swift/include -output "$job/native/NativeIDevice.xcframework"
    )
}

build_fixture() {
    # Rebuild the exact public project, using its placeholder configuration.
    local project="$job/jarvis"
    git init -q "$project"
    git -C "$project" fetch --quiet --depth=1 https://github.com/zong1235585/jarvis-watch.git "$fixture_rev"
    git -C "$project" checkout --quiet --detach FETCH_HEAD
    test "$(git -C "$project" rev-parse HEAD)" = "$fixture_rev"
    cp "$project/Config/Secrets.example.swift" "$project/Watch/Secrets.swift"
    xcodebuild -quiet -project "$project/Jarvis.xcodeproj" -scheme 'Jarvis Watch App' \
        -configuration Release -destination 'generic/platform=watchOS' \
        -derivedDataPath "$job/watch-derived" CODE_SIGNING_ALLOWED=NO build
    local watch="$job/watch-derived/Build/Products/Release-watchos/Jarvis Watch App.app"
    test -d "$watch/PlugIns/Jarvis Widget.appex"
    export JARVIS_WATCH_TEST_ZIP="$job/Jarvis-watchOS-device-unsigned.zip"
    ditto -c -k --keepParent "$watch" "$JARVIS_WATCH_TEST_ZIP"
}

compile_app() {
    if [[ -z ${JARVIS_WATCH_TEST_ZIP:-} ]]; then build_fixture; fi
    test -s "$JARVIS_WATCH_TEST_ZIP"
    export FAIRWAY_TEST_IPA="$stage/PersonalBuild/fixtures/Fairway-0.3.0-unsigned.ipa"
    cp -R "$job/native/NativeIDevice.xcframework" "$store/NativeIDevice.xcframework"
    cp "$job/native/native-tests.log" "$job/logs/"
    (
        cd "$store/Dependencies/SideSign"
        for suite in WatchSupportTests StandaloneWatchPayloadTests; do
            swift test --force-resolved-versions --filter "$suite" 2>&1 | tee "$job/logs/$suite.log"
            grep -Eq "Test Suite '$suite' passed" "$job/logs/$suite.log"
            grep -Eq 'Executed [1-9][0-9]* tests?, with 0 failures' "$job/logs/$suite.log"
        done
    )
    command -v ldid >/dev/null || brew install ldid
    (
        cd "$store" || exit 1
        make build || exit 1
        # Xcode enumerates synchronized resources before this IPA is generated.
        # The release source archive omits its prebuilt placeholder.
        unzip -tq AltStore/Resources/SideBackup.ipa || exit 1
        cp AltStore/Resources/SideBackup.ipa SideStore.xcarchive/Products/Applications/SideStore.app/ || exit 1
        make fakesign ipa
    ) > "$job/logs/xcode.log" 2>&1 || {
        tail -n 150 "$job/logs/xcode.log" >&2
        exit 1
    }
    python3 "$kit/build/package.py" verify --feature "$store/SideStore.ipa"
    cp "$store/SideStore.ipa" "$job/dist/SideStore-Watch-Signer.ipa"
    (
        cd "$job/dist"
        shasum -a 256 SideStore-Watch-Signer.ipa SideStore-Watch-Signer-source.zip > SHA256SUMS.txt
        shasum -a 256 -c SHA256SUMS.txt
    )
}

case "${1:-}" in
    prepare) prepare ;;
    native) native ;;
    app)
        python3 "$kit/feature/apply.py" "$store"
        python3 "$kit/ui/apply.py" "$store"
        python3 "$kit/build/package.py" source "$stage" "$kit" "$job/dist/SideStore-Watch-Signer-source.zip"
        compile_app
        ;;
    rebuild)
        # Extract the distributed source ZIP into WATCH_BUILD_DIR/source beforehand.
        mkdir -p "$job/dist" "$job/logs"
        python3 "$kit/build/package.py" source "$stage" "$kit" "$job/dist/SideStore-Watch-Signer-source.zip"
        native
        compile_app
        ;;
    *) echo "Usage: build.sh {prepare|native|app|rebuild}" >&2; exit 2 ;;
esac
