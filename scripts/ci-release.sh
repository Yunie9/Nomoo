#!/bin/sh
# The hosted runner is disposable. Never use its login keychain for signing.
set -eu
[ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] ||
    { echo 'For local signing use sh scripts/package.sh --release.' >&2; exit 1; }
test "${NOMOO_RELEASE_SIGNING:-}" = developer-id || exit 2
: "${NOMOO_RELEASE_STAGE:?Run the unsigned assembly step first}"
: "${RUNNER_TEMP:?Missing runner temporary directory}"
: "${NOMOO_P12_BASE64:?Set the base64 Developer ID Application PKCS#12 export}"
: "${NOMOO_P12_PASSWORD:?Set the export password}"
: "${NOMOO_SIGN_IDENTITY:?Set the Developer ID Application identity}"
: "${NOMOO_ASC_KEY_BASE64:?Set the base64 App Store Connect team API private key}"
: "${NOMOO_ASC_KEY_ID:?Set the App Store Connect key ID}"
: "${NOMOO_ASC_ISSUER_ID:?Set the App Store Connect issuer ID}"
# Do not pass the signing step's secrets on to Git, the build checks or the app.
p12_data=$NOMOO_P12_BASE64
p12_password=$NOMOO_P12_PASSWORD
api_key=$NOMOO_ASC_KEY_BASE64
key_id=$NOMOO_ASC_KEY_ID
issuer=$NOMOO_ASC_ISSUER_ID
unset NOMOO_P12_BASE64 NOMOO_P12_PASSWORD NOMOO_ASC_KEY_BASE64 NOMOO_ASC_KEY_ID NOMOO_ASC_ISSUER_ID
cd "$(dirname "$0")/.."
test "${NOMOO_RELEASE_STAGE%/*}" = "$PWD/.build/releases"
test ! -L "$NOMOO_RELEASE_STAGE"
test -d "$NOMOO_RELEASE_STAGE/Nomoo.app"
status=$(git status --porcelain --untracked-files=all)
test -z "$status"
umask 077
work=$(mktemp -d "$RUNNER_TEMP/nomoo-sign.XXXXXX")
keychain="$work/release.keychain-db"
cleanup() {
    result=$?
    if [ -e "$keychain" ]; then
        security delete-keychain "$keychain" || result=1
    fi
    rm -rf "$work" || result=1
    exit "$result"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
password=$(openssl rand -hex 32)
printf '%s' "$p12_data" | base64 -D >"$work/cert.p12"
printf '%s' "$api_key" | base64 -D >"$work/key.p8"
unset p12_data api_key
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 7200 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work/cert.p12" -k "$keychain" -P "$p12_password" -T /usr/bin/codesign
unset p12_password
rm "$work/cert.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
unset password
export NOMOO_SIGN_KEYCHAIN="$keychain" NOMOO_NOTARY_KEYCHAIN="$keychain" NOMOO_NOTARY_PROFILE=nomoo-ci
xcrun notarytool store-credentials "$NOMOO_NOTARY_PROFILE" --keychain "$keychain" \
    --key "$work/key.p8" --key-id "$key_id" --issuer "$issuer"
unset key_id issuer
rm "$work/key.p8"
umask 022
sh scripts/check-release.sh
sh scripts/finish-package.sh "$NOMOO_RELEASE_STAGE" release
