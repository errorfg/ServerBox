#!/usr/bin/env bash
# Run from any directory. All generated artifacts live under build/harmony.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
build=$root/build/harmony
sdk=${1:-$build/flutter-ohos}
deveco=${2:-/Applications/DevEco-Studio.app/Contents}
if [[ ! -x "$sdk/bin/flutter" || ! -d "$deveco/sdk/default/openharmony" ]]; then
    echo 'Usage: ohos/build.sh /absolute/path/to/flutter-ohos [DevEco-Studio.app/Contents]' >&2
    exit 1
fi
for tool in uv git rsync rustup cargo cmake jq go docker; do
    command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 1; }
done
git submodule update --init --recursive
export FLUTTER_ROOT=$sdk PUB_CACHE=$build/pub-cache
export JAVA_HOME=$deveco/jbr/Contents/Home DEVECO_SDK_HOME=$deveco/sdk
export GIT_LFS_SKIP_SMUDGE=1
export PATH="$sdk/bin:$deveco/tools/node/bin:$deveco/tools/ohpm/bin:$deveco/tools/hvigor/bin:$JAVA_HOME/bin:$(dirname "$(command -v rustup)"):$PATH"
RUSTUP_TOOLCHAIN=$(awk -F'"' '/^channel =/{print $2}' crates/sbm_ffi/rust-toolchain.toml)
export RUSTUP_TOOLCHAIN
rustup target add --toolchain "$RUSTUP_TOOLCHAIN" aarch64-unknown-linux-ohos
run=(uv run --project ohos/tool --locked)
"${run[@]}" ohos/tool/prepare.py
bash ohos/tool/native.sh

# The checked-in plugin signatures are for the pinned Linux builder's output.
# Rebuild in a fresh directory so removed plugins cannot survive another build.
wasm=$(mktemp -d "$build/plugins.XXXXXXXX")
"${run[@]}" scripts/plugin-dev.py build-bundled --docker --out-dir "$wasm"
"${run[@]}" ohos/tool/adapt.py "$wasm"
(
    cd "$build/app"
    flutter pub get --offline
    flutter build hap --release --no-codesign --no-pub
)
hap=$build/app/build/ohos/hap/entry-default-unsigned.hap
"${run[@]}" ohos/tool/verify.py "$hap" "$wasm"
mkdir -p "$build/out"
version=$(awk '/^version:/{print $2}' pubspec.yaml)
out=$build/out/ServerBox-${version}-unsigned.hap
cp "$hap" "$out"
printf 'HAP %s\n' "$out"
