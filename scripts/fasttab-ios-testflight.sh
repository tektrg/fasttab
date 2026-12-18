#!/usr/bin/env bash
# Archive FastTab Reader (ios/) in Release, export an App Store IPA, check its entitlements,
# upload it to TestFlight with the asc CLI and set the "What to Test" notes.
#
# Run ON THE PRO inside its GUI-session tmux (codesign needs the unlocked login keychain):
#   scripts/fasttab-ios-testflight.sh marketing/appstore/testflight-notes-<version>-<build>.txt
# The build number is whatever ios/project.yml says (bump + commit it first).
# Env: ASC_PROFILE (CraftAgentApstoreConnect), ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH.
#      NOTES_ONLY=1 — skip archive/upload; wait for this build number and set its notes
#      (resume after a timeout: re-uploading the same build number is rejected).
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:${PATH}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
bash "${repo_root}/scripts/check-cloudkit-env.sh" "${repo_root}"
# The Air keeps the iPhone Distribution cert in the fasttab-signing keychain, locked outside a
# login session: without this, archive/export fail with errSecInternalComponent.
source "${repo_root}/scripts/lib/signing-keychain.sh"
unlock_signing_keychain
notes_file="$(cd "${repo_root}" && realpath "${1:?usage: $0 <notes.txt>}")"

APP_ID=6828689539 # FastTab Reader (app.theindie.FastTabMobile)
TEAM_ID=56S46Y7CKN
# iPhone Distribution cert: on the Air it is in the fasttab-signing keychain; the newer "Apple
# Distribution" one sits in the Air's login keychain, locked outside a login → export errSecInternalComponent.
DIST_CERT="${DIST_CERT:-199AE79B2461B2C5C50301F3E5B059067A3AB3B7}"
export ASC_PROFILE="${ASC_PROFILE:-CraftAgentApstoreConnect}"
ASC_KEY_ID="${ASC_KEY_ID:-U9RVTQA9CK}"
ASC_ISSUER_ID="${ASC_ISSUER_ID:-61b86e20-5703-42b1-afc4-ecf9714f6013}"
ASC_KEY_PATH="${ASC_KEY_PATH:-${HOME}/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8}"

cd "${repo_root}/ios"
# Only what the iPhone app builds from must be clean (the shared checkout often holds other
# sessions' unrelated Mac/dashboard edits). Keep in sync with ios/project.yml packages.
ios_inputs=(. ../Package.swift ../Package.resolved ../Sources/FastTabSync)
[[ -z "$(git status --porcelain -- "${ios_inputs[@]}")" ]] || { echo "iOS build inputs are dirty; commit first:" >&2; git status --short -- "${ios_inputs[@]}" >&2; exit 1; }
build="$(grep -m1 -E '^[[:space:]]*CURRENT_PROJECT_VERSION:' project.yml | grep -oE '[0-9]+')"
version="$(grep -m1 -E '^[[:space:]]*MARKETING_VERSION:' project.yml | grep -oE '[0-9.]+')"
[[ -s "${notes_file}" ]] || { echo "notes file empty: ${notes_file}" >&2; exit 1; }
(( $(wc -c < "${notes_file}") <= 4000 )) || { echo "notes over 4000 chars" >&2; exit 1; }
echo "==> FastTab Reader ${version} (${build}) from $(git rev-parse --abbrev-ref HEAD)@$(git rev-parse --short HEAD)"

out="${repo_root}/.build/testflight/${build}"
if [[ "${NOTES_ONLY:-0}" != 1 ]]; then
rm -rf "${out}"; mkdir -p "${out}"
auth=(-allowProvisioningUpdates -authenticationKeyPath "${ASC_KEY_PATH}"
      -authenticationKeyID "${ASC_KEY_ID}" -authenticationKeyIssuerID "${ASC_ISSUER_ID}")

xcodegen generate -q
echo "==> archive"
xcodebuild -project FastTabMobile.xcodeproj -scheme FastTabMobile -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "${out}/FastTab.xcarchive" "${auth[@]}" \
  archive -quiet

# onnxruntime is a static library already linked into the app; Xcode still embeds an empty
# onnxruntime.framework shell whose min-iOS doesn't match its Info.plist → upload error 90208.
# Nothing loads it (no LC_LOAD_DYLIB), so drop it; export re-signs the app.
app="${out}/FastTab.xcarchive/Products/Applications/FastTabMobile.app"
if otool -L "${app}/FastTabMobile" | grep -q onnxruntime; then
  echo "app links onnxruntime.framework dynamically; not removing it" >&2; exit 1
fi
if [[ -d "${app}/Frameworks/onnxruntime.framework" ]]; then rm -r "${app}/Frameworks/onnxruntime.framework"; fi
rmdir "${app}/Frameworks" 2>/dev/null || true
# Build 17 was rejected for linking Screen Time frameworks without Family Controls: fail before
# export/upload if the app or any extension still links or references them.
bash "${repo_root}/scripts/check-no-screen-time.sh" "${app}"

cat > "${out}/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>${TEAM_ID}</string>
  <key>signingCertificate</key><string>${DIST_CERT}</string>
</dict></plist>
EOF
# The archive takes ~30 min; the signing keychain auto-locks meanwhile (build 18: export failed
# errSecInternalComponent), so unlock it again right before export re-signs.
unlock_signing_keychain
echo "==> export"
# On the Air, export ignores signingCertificate and picks the login keychain's "Apple Distribution"
# (locked over ssh → errSecInternalComponent, build 18). Hide every other keychain during export;
# fasttab-signing also holds the WWDR G3 intermediate the iPhone Distribution chain needs.
signing_kc="${HOME}/Library/Keychains/fasttab-signing.keychain-db"
if [[ -f "${signing_kc}" ]]; then
  saved_kcs="$(security list-keychains -d user | tr -d '"' | xargs)"
  security list-keychains -d user -s "${signing_kc}"
  trap 'security list-keychains -d user -s ${saved_kcs}' EXIT
fi
xcodebuild -exportArchive -archivePath "${out}/FastTab.xcarchive" -exportPath "${out}/export" \
  -exportOptionsPlist "${out}/ExportOptions.plist" "${auth[@]}" -quiet
if [[ -n "${saved_kcs:-}" ]]; then security list-keychains -d user -s ${saved_kcs}; trap - EXIT; fi
ipa="$(ls "${out}"/export/*.ipa)"
scripts/check-ipa-entitlements.sh "${ipa}"
if unzip -l "${ipa}" | grep -q "Frameworks/onnxruntime.framework/"; then
  echo "IPA still embeds onnxruntime.framework (upload would fail 90208)" >&2; exit 1
fi
mkdir -p "${out}/ipa-check" && unzip -q -o "${ipa}" -d "${out}/ipa-check"
codesign --verify --deep --strict "${out}/ipa-check/Payload/FastTabMobile.app"
bash "${repo_root}/scripts/check-no-screen-time.sh" "${out}/ipa-check/Payload/FastTabMobile.app"
echo "   signature ok, no onnxruntime shell"

echo "==> upload ${ipa##*/}"
asc builds upload --app "${APP_ID}" --ipa "${ipa}"
fi
echo "==> wait for processing (on timeout: NOTES_ONLY=1 $0 $1)"
asc builds wait --app "${APP_ID}" --build-number "${build}" --platform IOS --timeout 60m --fail-on-invalid
asc builds update --app "${APP_ID}" --build-number "${build}" --platform IOS --uses-non-exempt-encryption=false \
  || echo "   (encryption flag not updated; Info.plist already declares it)"
notes="$(cat "${notes_file}")"
asc builds test-notes update --app "${APP_ID}" --build-number "${build}" --platform IOS --locale en-US --whats-new "${notes}" \
  || asc builds test-notes create --app "${APP_ID}" --build-number "${build}" --platform IOS --locale en-US --whats-new "${notes}"
asc builds test-notes view --app "${APP_ID}" --build-number "${build}" --platform IOS --locale en-US
echo "==> TestFlight build ${build} uploaded"
