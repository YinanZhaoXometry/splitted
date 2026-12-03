#!/bin/bash
# 在登录钥匙串里创建固定的自签名代码签名证书“Splitted Development”。
# Config/Signing.xcconfig 默认用它签名，这样重新编译后辅助功能授权仍然有效。
# 只需运行一次。过程中系统会弹窗要求输入登录密码，以信任这个证书用于代码签名。

set -euo pipefail

NAME="Splitted Development"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
# 必须用系统自带的 LibreSSL：Homebrew 的 OpenSSL 3 默认生成的 .p12 无法被 security 导入。
OPENSSL=/usr/bin/openssl

if security find-identity -v -p codesigning | grep -q "\"$NAME\""; then
    echo "证书“$NAME”已存在，无需重复创建。"
    exit 0
fi

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

cat > "$WORK_DIR/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no

[dn]
CN = $NAME

[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -config "$WORK_DIR/cert.cnf" \
    -keyout "$WORK_DIR/key.pem" -out "$WORK_DIR/cert.pem" 2>/dev/null

P12_PASSWORD=$(uuidgen)
"$OPENSSL" pkcs12 -export -name "$NAME" \
    -inkey "$WORK_DIR/key.pem" -in "$WORK_DIR/cert.pem" \
    -out "$WORK_DIR/identity.p12" -passout "pass:$P12_PASSWORD"

security import "$WORK_DIR/identity.p12" -k "$KEYCHAIN" -P "$P12_PASSWORD" -T /usr/bin/codesign
echo "正在信任证书用于代码签名，请在弹窗中输入登录密码……"
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK_DIR/cert.pem"

echo
security find-identity -v -p codesigning | grep "\"$NAME\""
echo "完成。第一次构建时如果弹窗询问 codesign 是否可以使用这个密钥，选“始终允许”。"
