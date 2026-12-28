#!/usr/bin/env bash
# Makes the certificate that signs the released app, once per project, and stores it as secrets of the repository.
#
# macOS remembers the Screen Recording permission by signature. With the same certificate for every release the permission
# survives updates. Anyone can make one for free, but it does not replace a Developer ID: macOS still warns about the first
# download. Keep the folder somewhere safe. A new certificate means that everyone is asked for the permission again.
#
# Usage: scripts/make-certificate.sh <new folder outside the repository>
set -euo pipefail
FOLDER="${1:?Name a new folder outside the repository}"
[[ ! -e "$FOLDER" ]] || { echo "$FOLDER exists already." >&2; exit 1; }
umask 077
mkdir -p "$FOLDER"
FOLDER="$(cd "$FOLDER" && pwd -P)"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
if [[ "$FOLDER/" == "$ROOT/"* ]]; then
  rmdir "$FOLDER"
  echo "The certificate must not be inside the repository." >&2
  exit 1
fi
cat > "$FOLDER/request.cnf" <<'CONFIG'
[req]
distinguished_name = name
x509_extensions = usage
prompt = no
[name]
CN = Kadraj Release
[usage]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONFIG
# The system's own openssl writes a format that the keychain reads.
printf '%s' "$(/usr/bin/openssl rand -hex 24)" > "$FOLDER/password.txt"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$FOLDER/request.cnf" -keyout "$FOLDER/key.pem" -out "$FOLDER/certificate.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$FOLDER/key.pem" -in "$FOLDER/certificate.pem" -name "Kadraj Release" -passout "file:$FOLDER/password.txt" -out "$FOLDER/certificate.p12"
rm "$FOLDER/request.cnf" "$FOLDER/key.pem"
/usr/bin/base64 -i "$FOLDER/certificate.p12" -o "$FOLDER/certificate.base64"
cat <<TEXT
Made in $FOLDER
Store it in the repository with:

  gh secret set SIGNING_CERTIFICATE < "$FOLDER/certificate.base64"
  gh secret set SIGNING_PASSWORD < "$FOLDER/password.txt"
TEXT
