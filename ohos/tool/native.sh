#!/usr/bin/env bash
# Called from the repository root by ohos/build.sh after the first pub get.
set -euo pipefail
build=$PWD/build/harmony
app=$build/app
ndk=$DEVECO_SDK_HOME/default/openharmony/native
target=aarch64-unknown-linux-ohos
cc=$ndk/llvm/bin/$target-clang
export CC_aarch64_unknown_linux_ohos="$cc"
export CXX_aarch64_unknown_linux_ohos="$ndk/llvm/bin/$target-clang++"
export AR_aarch64_unknown_linux_ohos="$ndk/llvm/bin/llvm-ar"
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER="$cc"
export BINDGEN_EXTRA_CLANG_ARGS_aarch64_unknown_linux_ohos="--target=aarch64-linux-ohos --sysroot=$ndk/sysroot"
export CARGO_TARGET_DIR=$build/target
out=$build/native
mkdir -p "$out"

cargo_args=(build --release --locked --target "$target")
cargo "${cargo_args[@]}" -p sbm_ffi
cargo "${cargo_args[@]}" --manifest-path packages/fl_lib/rust/Cargo.toml -p fl_lib_ffi
pi=$app/packages/fl_pi_llm/fl_pi_llm/rust/Cargo.toml
header=$PWD/ohos/tool/ohos_sqlite.h
cargo "${cargo_args[@]}" --manifest-path "$pi"
cargo "${cargo_args[@]}" --manifest-path "$build/rage/Cargo.toml"
for name in sbm_ffi fl_lib_ffi fl_pi_llm rage_ffi; do
    "$ndk/llvm/bin/llvm-strip" --strip-unneeded \
        "$CARGO_TARGET_DIR/$target/release/lib$name.so" -o "$out/lib$name.so"
done

# Reuse the exact locked SQLite3MC amalgamation that the agent uses. The
# plugin's precompiled Linux library is glibc-based and won't load on OHOS.
sqlite=$(cargo metadata --manifest-path "$pi" --locked --offline --format-version 1 \
    --filter-platform "$target" | jq -er '.packages[] | select(.name=="sqlite3mc-src") | .manifest_path')
sqlite=$(dirname "$sqlite")/sqlite3mc/sqlite3mc_amalgamation.c
if [[ ! -e "$out/libsqlite3.so" || "$sqlite" -nt "$out/libsqlite3.so" ||
      "$header" -nt "$out/libsqlite3.so" || "$0" -nt "$out/libsqlite3.so" ]]; then
    "$cc" -shared -fPIC -O2 -march=armv8-a+crypto -include "$header" \
        -DSQLITE_CORE -DSQLITE_THREADSAFE=1 -DSQLITE_ENABLE_COLUMN_METADATA \
        -DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_RTREE -DSQLITE_TEMP_STORE=3 \
        -DSQLITE_USE_URI=1 -Wl,-z,defs "$sqlite" -o "$out/libsqlite3.so"
fi
"$cc" -shared -fPIC -O2 -DDART_SHARED_LIB -Ipackages/fl_tty/src -Wl,-z,defs \
    packages/fl_tty/src/flutter_pty.c -o "$out/libfl_tty.so"

# Use the Linux/arm64 Go runtime with the OHOS sysroot and external linker.
# Only the app's userspace network engine is built. No system VPN is installed.
(
    cd native/tailscale
    tags=$(awk '/^ts_/{print}' build_tags.txt | paste -sd, -)
    CGO_ENABLED=1 GOOS=linux GOARCH=arm64 CC="$cc" \
        go build -mod=readonly -trimpath -buildvcs=false -tags "$tags" \
        -ldflags='-s -w' -buildmode=c-shared -o "$out/libserverbox_tsnet.so" .
)
