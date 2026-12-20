#!/bin/bash
# Shared by the build and the standalone widget preview. Source from the project root.
signing_team() {
    local team
    team=$(codesign -dv "$1" 2>&1 | awk -F= '/^TeamIdentifier=/ {print $2}')
    if [[ ! "$team" =~ ^[A-Z0-9]{10}$ ]]; then
        echo "Expected a code signature with an Apple team identifier." >&2
        return 1
    fi
    echo "$team"
}

prepare_signing() {
    local scratch="$1" installed="$HOME/Applications/Wattcher.app" available
    available=$(security find-identity -v -p codesigning | awk '/"Apple Development: / {print $2}')
    identity=$(printf '%s' "${SIGN_IDENTITY:-}" | tr '[:lower:]' '[:upper:]')
    # Prefer the certificate that signed the installed app on multi-team Macs.
    if [[ -z "$identity" && -d "$installed" ]] &&
        codesign -d --extract-certificates="$scratch/existing" "$installed" 2>/dev/null &&
        [[ -s "$scratch/existing0" ]]; then
        identity=$(shasum -a 1 "$scratch/existing0" | awk '{print toupper($1)}')
        if ! grep -Fxq "$identity" <<< "$available"; then identity=""; fi
    fi
    if [[ -z "$identity" ]]; then identity="$available"; fi
    if [[ ! "$identity" =~ ^[0-9A-F]{40}$ ]] || ! grep -Fxq "$identity" <<< "$available"; then
        echo "Set SIGN_IDENTITY to one Apple Development certificate's SHA-1 fingerprint." >&2
        echo "List available identities with: security find-identity -v -p codesigning" >&2
        return 1
    fi

    # The suffix in a certificate's display name can differ from its team ID.
    # Ask codesign for the team before creating the shared container entitlement.
    printf 'int main(void) { return 0; }\n' | xcrun clang -x c - -o "$scratch/probe"
    codesign -f --timestamp=none --sign "$identity" "$scratch/probe"
    team=$(signing_team "$scratch/probe")
    prepare_entitlements "$scratch"
}

prepare_entitlements() {
    local scratch="$1"
    group="$team.io.emeren.wattcher"
    entitlements="$scratch/Wattcher.entitlements"
    sed "s/__WATTCHER_GROUP__/$group/g" Resources/Wattcher.entitlements > "$entitlements"
}
