#!/usr/bin/env bash
# One-time setup: Developer ID signing and notarization for CI.
#
#   scripts/release/setup-signing.sh TEAM_ID ISSUER_ID [AuthKey_XXXX.p8]
#
# What it does, all on this Mac:
#   1. Makes a private key and a certificate signing request (CSR).
#   2. Opens the Apple page to make a "Developer ID Application" certificate
#      and shows the CSR in Finder. You upload it and click Download.
#   3. Waits for the .cer in ~/Downloads, pairs it with the key, and imports
#      the identity into your login keychain (local builds can sign too).
#   4. Stores the GitHub secrets with `gh secret set`:
#      MACOS_CERT_P12_BASE64, MACOS_CERT_PASSWORD, APPLE_TEAM_ID and,
#      when an App Store Connect key (AuthKey_*.p8) is in ~/Downloads,
#      NOTARY_KEY_P8_BASE64, NOTARY_KEY_ID, NOTARY_ISSUER_ID.
#   5. Deletes the temporary files and starts the Release workflow.
#
# The private key never leaves this Mac except as an encrypted GitHub secret.
# Needs: macOS, gh (signed in), /usr/bin/openssl.
set -euo pipefail

REPO="${ANNOTATE_REPO:-JavierTSalas/annotate}"
BRANCH="${ANNOTATE_RELEASE_BRANCH:-claude/project-thread-6q9s1f}"
TEAM_ID="${1:?usage: setup-signing.sh TEAM_ID ISSUER_ID [AuthKey.p8]}"
ISSUER_ID="${2:-}"
P8="${3:-}"
OPENSSL=/usr/bin/openssl

say() { printf '\033[1;38;2;255;91;69m==>\033[0m %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == Darwin ]] || die "run this on your Mac"
[[ "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || die "TEAM_ID must be 10 letters or digits"
command -v gh >/dev/null || die "install gh first: brew install gh"
gh auth status >/dev/null 2>&1 || die "sign in first: gh auth login"

WORK="$(mktemp -d)"
chmod 700 "$WORK"
trap 'rm -rf "$WORK"' EXIT
CSR="$HOME/Desktop/Annotate-DeveloperID.csr"

# 1. Key and CSR.
say "Make a private key and a CSR"
"$OPENSSL" genrsa -out "$WORK/key.pem" 2048 2>/dev/null
"$OPENSSL" req -new -key "$WORK/key.pem" -out "$CSR" \
    -subj "/CN=Annotate Developer ID/O=$TEAM_ID/C=US"

# 2. Certificate page.
START="$(date +%s)"
say "In the browser: choose Developer ID, then G2 Sub-CA, upload the CSR on your Desktop, click Continue, then Download."
open "https://developer.apple.com/account/resources/certificates/add"
open -R "$CSR"

# 3. Wait for the downloaded certificate.
say "Waiting for the .cer in ~/Downloads (15 min max)…"
CER=""
for _ in $(seq 1 450); do
    while IFS= read -r f; do
        [[ "$(stat -f %m "$f")" -ge "$START" ]] && { CER="$f"; break; }
    done < <(ls -t "$HOME"/Downloads/*.cer 2>/dev/null || true)
    [[ -n "$CER" ]] && break
    sleep 2
done
[[ -n "$CER" ]] || die "no new .cer in ~/Downloads"
say "Found $CER"

"$OPENSSL" x509 -inform DER -in "$CER" -out "$WORK/cert.pem" 2>/dev/null \
    || "$OPENSSL" x509 -in "$CER" -out "$WORK/cert.pem"
SUBJECT="$("$OPENSSL" x509 -in "$WORK/cert.pem" -noout -subject)"
[[ "$SUBJECT" == *"Developer ID Application"* ]] || die "not a Developer ID Application certificate: $SUBJECT"
[[ "$SUBJECT" == *"$TEAM_ID"* ]] || die "certificate is for another team: $SUBJECT"
[[ "$("$OPENSSL" x509 -in "$WORK/cert.pem" -noout -modulus)" == \
   "$("$OPENSSL" rsa -in "$WORK/key.pem" -noout -modulus 2>/dev/null)" ]] \
    || die "the certificate does not match the key from this run"

PASS="$("$OPENSSL" rand -hex 24)"
"$OPENSSL" pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -name "Annotate Developer ID" -out "$WORK/devid.p12" -passout "pass:$PASS"
security import "$WORK/devid.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
    -P "$PASS" -T /usr/bin/codesign >/dev/null \
    && say "Imported the identity into the login keychain" \
    || say "Keychain import skipped (CI secrets still work)"

# 4. Secrets.
say "Store GitHub secrets in $REPO"
base64 -i "$WORK/devid.p12" | gh secret set MACOS_CERT_P12_BASE64 -R "$REPO"
gh secret set MACOS_CERT_PASSWORD -R "$REPO" --body "$PASS"
gh secret set APPLE_TEAM_ID -R "$REPO" --body "$TEAM_ID"

if [[ -z "$P8" ]]; then
    P8="$(ls -t "$HOME"/Downloads/AuthKey_*.p8 2>/dev/null | head -n 1 || true)"
fi
if [[ -n "$P8" && -n "$ISSUER_ID" ]]; then
    KEY_ID="$(basename "$P8" .p8)"; KEY_ID="${KEY_ID#AuthKey_}"
    base64 -i "$P8" | gh secret set NOTARY_KEY_P8_BASE64 -R "$REPO"
    gh secret set NOTARY_KEY_ID -R "$REPO" --body "$KEY_ID"
    gh secret set NOTARY_ISSUER_ID -R "$REPO" --body "$ISSUER_ID"
    say "Notary key $KEY_ID stored. Keep $P8 somewhere safe or delete it: Apple gives it once."
else
    say "No AuthKey_*.p8 or no ISSUER_ID: builds are signed but not notarized."
fi

# 5. Clean up and build.
rm -f "$CSR" "$CER"
gh workflow run release.yml -R "$REPO" --ref "$BRANCH" >/dev/null 2>&1 \
    && say "Started the Release workflow on $BRANCH" \
    || say "Push to $BRANCH to start a signed build"
say "Done."
