#!/usr/bin/env bash
# Exercise the actual cache input stream without Swift or edits to the checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
core=cmd/ios-app/Packages/PWUsageCore/Sources
builder=cmd/next-app/scripts/build-pwusage-core-wasm.sh
for path in "$core" "$builder" cmd/next-app/.swift-version cmd/next-app/wasm/PWUsageCoreBridge.swift .github/workflows/ci.yml; do
    mkdir -p "$fixture/$(dirname "$path")"
    cp -R "$path" "$fixture/$path"
done

cd "$fixture"
git init -q
snapshot() {
    git add -f .
    git -c user.name=CI -c user.email=ci@example.invalid commit -qm fixture --no-gpg-sign
    bash "$builder" --cache-inputs | git hash-object --stdin
}

baseline=$(snapshot)
echo '// unrelated' > "$core/PWUsageCore/Unrelated.swift"
echo 'notes' > "$core/PWUsageBilling/README.md"
[[ "$(snapshot)" == "$baseline" ]] || { echo 'Unrelated files invalidated Wasm'; exit 1; }

previous=$baseline
for path in "$core/PWUsageCore/BillPricing/BillOutlook.swift" "$core/PWUsageBilling/New file.swift" \
    cmd/next-app/wasm/PWUsageCoreBridge.swift cmd/next-app/.swift-version "$builder" .github/workflows/ci.yml; do
    printf '\n# changed\n' >> "$path"
    current=$(snapshot)
    [[ "$current" != "$previous" ]] || { echo "Missing Wasm input: $path"; exit 1; }
    previous=$current
done
mv "$core/PWUsageBilling/New file.swift" "$core/PWUsageBilling/Renamed.swift"
renamed=$(snapshot)
[[ "$renamed" != "$previous" ]] || { echo 'Rename did not invalidate Wasm'; exit 1; }
rm "$core/PWUsageBilling/Renamed.swift"
[[ "$(snapshot)" != "$renamed" ]] || { echo 'Deletion did not invalidate Wasm'; exit 1; }
ln -s BillPricing.swift "$core/PWUsageBilling/Link.swift"
if bash "$builder" --cache-inputs >/dev/null 2>&1; then
    echo 'Symlinked sources cannot be keyed safely'
    exit 1
fi
