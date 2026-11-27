#!/bin/bash
# 自己署名のコード署名証明書 "G2 Captions Dev" をログインキーチェーンに作る。
# macOSの権限は署名に結び付くので、ビルドのたびに許可が外れないようにするための証明書。
set -euo pipefail

NAME="G2 Captions Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "証明書 \"$NAME\" はすでにあります。"
else
  OPENSSL="openssl"
  [ -x /opt/homebrew/bin/openssl ] && OPENSSL=/opt/homebrew/bin/openssl
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  PASS="g2captions-tmp"

  cat > "$TMP/openssl.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
  "$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/openssl.cnf"
  P12_ARGS=()
  if "$OPENSSL" version | grep -q "OpenSSL 3"; then P12_ARGS=(-legacy); fi
  "$OPENSSL" pkcs12 -export "${P12_ARGS[@]}" -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -name "$NAME" -out "$TMP/id.p12" -passout "pass:$PASS"
  security import "$TMP/id.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign
  cp "$TMP/cert.pem" "$HOME/.g2captions-dev-cert.pem"
  echo "証明書 \"$NAME\" を作成して取り込みました。"
fi

# ここから先はオーナーのパスワード入力が必要なので別手順にしている。
if security find-identity -v -p codesigning | grep -q "$NAME"; then
  echo "コード署名用に信頼済みです。"
else
  CERT="$HOME/.g2captions-dev-cert.pem"
  [ -f "$CERT" ] || security find-certificate -c "$NAME" -p "$KEYCHAIN" > "$CERT"
  echo
  echo "次のコマンドをオーナーが実行してください（パスワード入力が必要です）。"
  echo "  security add-trusted-cert -r trustRoot -p codeSign -k \"$KEYCHAIN\" \"$CERT\""
fi
