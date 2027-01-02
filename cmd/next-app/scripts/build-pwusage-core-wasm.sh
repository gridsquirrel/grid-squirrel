#!/usr/bin/env bash
set -euo pipefail

app_dir="$(cd "$(dirname "$0")/.." && pwd)"

# The Wasm SDK only loads with the exact compiler release it was built for, pinned in
# .swift-version. swiftly's `swift` reads that file from the working directory, so run from the
# app folder. CI uses the swift:<version> container. Without swiftly on macOS, Xcode's `swift`
# comes first on PATH and is usually a different release, so fall back to the matching
# swift.org toolchain when one is installed.
cd "$app_dir"

# Expand the same paths for staging and CI cache lookup, before loading Swift.
core=../ios-app/Packages/PWUsageCore/Sources
sources=(
    wasm/PWUsageCoreBridge.swift
    "$core"/PWUsageCore/BillPricing/{BillOutlook,BillOutlookShift}.swift
    "$core"/PWUsageCore/SharedModels/BillOutlookModels.swift
    "$core"/PWUsageCore/SolarLayout/SiteHistoryCheckpoints.swift
    "$core"/PWUsageBilling/*.swift
    "$core"/PWUsageSavings/*.swift
    "$core"/PWUsageSolarLayout/*.swift
    "$core"/PWUsageCalendar/*.swift
    "$core"/PWUsageSolarHealth/*.swift
    "$core"/PWUsageSolarForecast/*.swift
    "$core"/PWUsageSmartShift/*.swift
)

if [[ "${1:-}" == --cache-inputs ]]; then
    # Git hashes a symlink's destination name, while cp reads its target.
    for source in "${sources[@]}"; do
        if [[ ! -f "$source" || -L "$source" ]]; then
            echo "Expected a regular Wasm source: $source" >&2
            exit 1
        fi
    done
    # Include paths, modes and blob IDs. The workflow pins the SDK, image and Binaryen.
    git --literal-pathspecs ls-tree -z --full-name HEAD -- "${sources[@]}" \
        .swift-version scripts/build-pwusage-core-wasm.sh ../../.github/workflows/ci.yml
    exit
fi

swift_release="swift-$(tr -d '[:space:]' < .swift-version)-RELEASE"
sdk="${swift_release}_wasm"

swift_matches() { swift --version 2>/dev/null | grep -q "($swift_release)"; }

if ! swift_matches && [ "$(uname -s)" = "Darwin" ] && [ -z "${TOOLCHAINS:-}" ]; then
    for toolchain_dir in "$HOME/Library/Developer/Toolchains" /Library/Developer/Toolchains; do
        plist="$toolchain_dir/$swift_release.xctoolchain/Info.plist"
        if [ -f "$plist" ]; then
            TOOLCHAINS="$(plutil -extract CFBundleIdentifier raw "$plist")"
            export TOOLCHAINS
            break
        fi
    done
fi

if ! swift_matches; then
    echo "error: $swift_release is required to build the Wasm module; found: $(swift --version 2>&1 | head -1)" >&2
    echo "Install it with swiftly (https://www.swift.org/install/): 'swiftly install' in $app_dir reads .swift-version." >&2
    exit 1
fi
if ! swift sdk list 2>/dev/null | grep -qx "$sdk"; then
    echo "error: Swift SDK $sdk is not installed." >&2
    echo "Install it with the 'swift sdk install' command in .github/workflows/ci.yml (job scope)." >&2
    exit 1
fi
build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT

mkdir -p "$build_dir/Sources/PWUsageCoreWasm"
cp "${sources[@]}" "$build_dir/Sources/PWUsageCoreWasm/"

cat > "$build_dir/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PWUsageCoreWasm",
    targets: [.executableTarget(name: "PWUsageCoreWasm")]
)
SWIFT

build_args=(--package-path "$build_dir" -c release --swift-sdk "$sdk"
    -Xswiftc -Osize
    -Xswiftc -Xclang-linker -Xswiftc -mexec-model=reactor
    -Xlinker --export=pw_allocate
    -Xlinker --export=pw_free
    -Xlinker --export=bill_price
    -Xlinker --export=bill_outlook_evaluate
    -Xlinker --export=savings_evaluate
    -Xlinker --export=savings_cycles
    -Xlinker --export=savings_price_run
    -Xlinker --export=savings_finish
    -Xlinker --export=solar_health_evaluate
    -Xlinker --export=solar_health_evaluate_year
    -Xlinker --export=solar_health_finish
    -Xlinker --export=solar_layout_detect
    -Xlinker --export=solar_layout_classify_days
    -Xlinker --export=site_history_checkpoint_eval
    -Xlinker --export=solar_forecast_open_meteo
    -Xlinker --export=solar_forecast_correct
    -Xlinker --export=smart_shift_evaluate
    -Xlinker --export=smart_shift_job_metadata
    -Xlinker --export=smart_shift_car_estimate
    -Xlinker --strip-all)
swift build "${build_args[@]}"
binary_dir="$(swift build "${build_args[@]}" --show-bin-path)"
wasm_in="$binary_dir/PWUsageCoreWasm.wasm"
wasm_out="$app_dir/wasm/pwusage-core.wasm"
if command -v wasm-opt >/dev/null 2>&1; then
    # Enable standard Wasm 2.0 features explicitly rather than --all-features:
    # Binaryen 133+ enables experimental proposals (e.g. compact-imports, 0x7e)
    # under --all-features that Node's V8 rejects at WebAssembly.compile time.
    wasm-opt -O1 \
        --enable-bulk-memory \
        --enable-sign-ext \
        --enable-mutable-globals \
        --enable-nontrapping-float-to-int \
        --enable-reference-types \
        --enable-multivalue \
        --enable-simd \
        --enable-tail-call \
        --enable-extended-const \
        --strip-debug --strip-producers "$wasm_in" -o "$wasm_out"
elif [ "${CI:-}" = "true" ]; then
    echo "error: wasm-opt (binaryen) is required in CI" >&2
    exit 1
else
    cp "$wasm_in" "$wasm_out"
fi
rm -f "$app_dir/wasm/bill-pricing.wasm" "$app_dir/wasm/bill-pricing.wasm.gz"
