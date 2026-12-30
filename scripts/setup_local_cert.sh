#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="${CERT_NAME:-Aura Family Local Signer}"
FORCE_CREATE=0

for arg in "$@"; do
    case "$arg" in
        --force|-f)
            FORCE_CREATE=1
            ;;
        --help|-h)
            cat <<EOF
用法: ./scripts/setup_local_cert.sh [--force]

在当前用户登录钥匙串中生成并信任 Aura 家族共享的本机持久化代码签名证书（默认通用名: "${CERT_NAME}"）。
用于固定 AuraWall / DiskLens 等同门软件重编译后的代码签名身份，避免 macOS TCC（位置、文件夹访问等权限）因 Ad-hoc CDHash 变化而掉权限。

参数与环境变量:
  --force, -f   即使钥匙串中已存在可用代码签名证书，仍强制重新生成并导入
  CERT_NAME     自定义证书通用名（默认: Aura Family Local Signer）
EOF
            exit 0
            ;;
        *)
            echo "错误：未知参数 '$arg'（请使用 --help 查看用法）" >&2
            exit 1
            ;;
    esac
done

for cmd in openssl security; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "错误：未找到必需的系统工具 '$cmd'" >&2
        exit 1
    fi
done

KEYCHAIN_PATH="${KEYCHAIN_PATH:-$HOME/Library/Keychains/login.keychain-db}"
if [ ! -f "$KEYCHAIN_PATH" ] && [ -f "$HOME/Library/Keychains/login.keychain" ]; then
    KEYCHAIN_PATH="$HOME/Library/Keychains/login.keychain"
fi
if [ ! -f "$KEYCHAIN_PATH" ]; then
    DEFAULT_KC="$(security default-keychain -d user 2>/dev/null | tr -d ' "\n\r' || true)"
    if [ -n "$DEFAULT_KC" ] && [ -f "$DEFAULT_KC" ]; then
        KEYCHAIN_PATH="$DEFAULT_KC"
    fi
fi

if [ ! -f "$KEYCHAIN_PATH" ]; then
    echo "错误：无法定位登录钥匙串文件 ($KEYCHAIN_PATH)" >&2
    exit 1
fi

if [ "$FORCE_CREATE" -ne 1 ]; then
    EXISTING_IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    MATCHED_LINE=""

    for candidate in "$CERT_NAME" "Aura Family Local Signer" "AuraWall Local Signer" "DiskLens Local Signer"; do
        LINE="$(printf '%s\n' "$EXISTING_IDENTITIES" | grep -E '[0-9A-Fa-f]{40}' | grep -F "\"${candidate}\"" | head -n 1 || true)"
        if [ -n "$LINE" ]; then
            MATCHED_LINE="$LINE"
            break
        fi
    done

    if [ -z "$MATCHED_LINE" ]; then
        LINE="$(printf '%s\n' "$EXISTING_IDENTITIES" | grep -E '[0-9A-Fa-f]{40}' | grep -F "\"Apple Development" | head -n 1 || true)"
        if [ -n "$LINE" ]; then
            MATCHED_LINE="$LINE"
        fi
    fi

    if [ -n "$MATCHED_LINE" ]; then
        TRIMMED_LINE="$(printf '%s' "$MATCHED_LINE" | sed -E 's/^[[:space:]]+//')"
        echo "✅ 检测到钥匙串中已存在可用的家族/开发代码签名证书："
        echo "   ${TRIMMED_LINE}"
        echo "💡 ./scripts/build_app.sh 会自动识别并复用该证书，无需重复创建（如需强制新建请传入 --force）。"
        exit 0
    fi
fi

TMP_DIR="$(mktemp -d)"
cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

CONF_FILE="$TMP_DIR/codesign.cnf"
KEY_FILE="$TMP_DIR/codesign.key"
CRT_FILE="$TMP_DIR/codesign.crt"
P12_FILE="$TMP_DIR/codesign.p12"
P12_PASS="$(openssl rand -hex 16)"

cat <<EOF > "$CONF_FILE"
[ req ]
distinguished_name = req_distinguished_name
x509_extensions = v3_codesign
prompt = no

[ req_distinguished_name ]
CN = ${CERT_NAME}
O = Aura Family Local Development

[ v3_codesign ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

echo "==> [1/3] 正在生成 10 年期 (3650 天) RSA-2048 本地代码签名自签证书 (${CERT_NAME})..."
openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$KEY_FILE" \
    -out "$CRT_FILE" \
    -days 3650 \
    -config "$CONF_FILE" \
    -extensions v3_codesign >/dev/null 2>&1

if ! openssl pkcs12 -export -legacy \
    -inkey "$KEY_FILE" \
    -in "$CRT_FILE" \
    -out "$P12_FILE" \
    -name "$CERT_NAME" \
    -passout "pass:${P12_PASS}" >/dev/null 2>&1; then
    openssl pkcs12 -export \
        -inkey "$KEY_FILE" \
        -in "$CRT_FILE" \
        -out "$P12_FILE" \
        -name "$CERT_NAME" \
        -passout "pass:${P12_PASS}" >/dev/null 2>&1
fi

echo "==> [2/3] 正在将证书与私钥导入登录钥匙串 (${KEYCHAIN_PATH})..."
security import "$P12_FILE" \
    -k "$KEYCHAIN_PATH" \
    -P "$P12_PASS" \
    -f pkcs12 \
    -T /usr/bin/codesign \
    -T /usr/bin/security >/dev/null

echo "==> [3/3] 正在配置代码签名根信任策略（若弹出系统钥匙串密码或 Touch ID 验证框，请确认授权）..."
security add-trusted-cert -d -r trustRoot -p codeSign -k "$KEYCHAIN_PATH" "$CRT_FILE"

VERIFIED_LINE="$(security find-identity -v -p codesigning 2>/dev/null | grep -E '[0-9A-Fa-f]{40}' | grep -F "\"${CERT_NAME}\"" | head -n 1 || true)"
if [ -n "$VERIFIED_LINE" ]; then
    echo "✅ 持久化本地代码签名证书配置完成！"
    echo "   $(printf '%s' "$VERIFIED_LINE" | sed -E 's/^[[:space:]]+//')"
    echo "🎉 此后编译 AuraWall 或 DiskLens 时，./scripts/build_app.sh 将自动共享复用该证书，重编译不再丢失 macOS TCC 权限。"
else
    echo "⚠️  证书已导入钥匙串，但尚未在有效代码签名身份列表中检出；请打开「钥匙串访问」确认 \"${CERT_NAME}\" 的「代码签名」信任项已设为「始终信任」。"
fi
