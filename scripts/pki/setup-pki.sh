#!/bin/bash
set -e
umask 077

# Ensure dependencies are available (like jq)
if ! command -v jq &> /dev/null; then
    echo "Error: jq is required but not installed. Please install jq and try again." >&2
    exit 1
fi

echo "Waiting for Vault to start..."
sleep 3

# Check if initialized
STATUS=$(docker exec vault-pki-demo vault status -format=json 2>/dev/null || true)
if echo "$STATUS" | grep -q '"initialized": true'; then
    echo "Vault is already initialized."
    
    KEYS_FILE=""
    if [ -f "vault-keys.txt" ]; then
        KEYS_FILE="vault-keys.txt"
    elif [ -f "config/vault-keys.txt" ]; then
        KEYS_FILE="config/vault-keys.txt"
    fi

    if [ -n "$KEYS_FILE" ]; then
        UNSEAL_KEY=$(grep -m1 '^UNSEAL_KEY=' "$KEYS_FILE" | cut -d'=' -f2- | tr -d '\r')
        if [ -n "$UNSEAL_KEY" ]; then
            echo "Unsealing..."
            docker exec vault-pki-demo vault operator unseal "$UNSEAL_KEY" || true
        else
            echo "UNSEAL_KEY not found in $KEYS_FILE. Please unseal manually."
        fi
    else
        echo "Please unseal manually."
    fi
    exit 0
fi

echo "Initializing Vault..."
INIT_JSON=$(docker exec vault-pki-demo vault operator init -key-shares=1 -key-threshold=1 -format=json)
UNSEAL_KEY=$(echo "$INIT_JSON" | jq -r .unseal_keys_b64[0])
ROOT_TOKEN=$(echo "$INIT_JSON" | jq -r .root_token)

if [ "${VAULT_PERSIST_KEYS:-false}" = "true" ]; then
    printf 'UNSEAL_KEY=%s\nROOT_TOKEN=%s\n' "$UNSEAL_KEY" "$ROOT_TOKEN" > config/vault-keys.txt
    chmod 600 config/vault-keys.txt
fi

echo "Unsealing Vault..."
docker exec vault-pki-demo vault operator unseal "$UNSEAL_KEY"

echo "Logging in..."
docker exec vault-pki-demo vault login "$ROOT_TOKEN"

echo "Running PKI setup..."

# Enable Root CA
docker exec vault-pki-demo vault secrets enable -path=pki pki || true
docker exec vault-pki-demo vault secrets tune -max-lease-ttl=87600h pki || true

# Try ML-DSA-65, fallback to RSA if unsupported
USING_FALLBACK=false
if ! docker exec vault-pki-demo vault write pki/root/generate/internal \
  common_name="My Organization Root CA" \
  issuer_name="root-2026" \
  ttl=87600h key_type=ml-dsa-65 2>/tmp/setup-root-err.log; then
    if grep -q "unsupported" /tmp/setup-root-err.log || grep -q "invalid" /tmp/setup-root-err.log || grep -q "Error" /tmp/setup-root-err.log; then
        echo "ML-DSA-65 key type is not supported by this Vault instance. Falling back to RSA 4096..."
        docker exec vault-pki-demo vault write pki/root/generate/internal \
          common_name="My Organization Root CA" \
          issuer_name="root-2026" \
          ttl=87600h key_type=rsa key_bits=4096
        USING_FALLBACK=true
    else
        cat /tmp/setup-root-err.log
        exit 1
    fi
fi

docker exec vault-pki-demo vault write pki/config/urls \
  issuing_certificates="http://127.0.0.1:8200/v1/pki/ca" \
  crl_distribution_points="http://127.0.0.1:8200/v1/pki/crl"

# Enable Intermediate CA
docker exec vault-pki-demo vault secrets enable -path=pki_int pki || true
docker exec vault-pki-demo vault secrets tune -max-lease-ttl=43800h pki_int || true

if [ "$USING_FALLBACK" = "true" ]; then
    docker exec vault-pki-demo vault write -format=json pki_int/intermediate/generate/internal \
      common_name="My Organization Intermediate CA" \
      issuer_name="intermediate-2026" \
      key_type=rsa key_bits=4096 | jq -r ".data.csr" > intermediate.csr
else
    docker exec vault-pki-demo vault write -format=json pki_int/intermediate/generate/internal \
      common_name="My Organization Intermediate CA" \
      issuer_name="intermediate-2026" \
      key_type=ml-dsa-65 | jq -r ".data.csr" > intermediate.csr
fi

docker cp intermediate.csr vault-pki-demo:/tmp/intermediate.csr

# Sign Intermediate CA
docker exec vault-pki-demo vault write -format=json pki/root/sign-intermediate \
  csr=@/tmp/intermediate.csr \
  format=pem_bundle \
  ttl=43800h | jq -r ".data.certificate" > intermediate.cert.pem

docker cp intermediate.cert.pem vault-pki-demo:/tmp/intermediate.cert.pem

docker exec vault-pki-demo vault write pki_int/intermediate/set-signed certificate=@/tmp/intermediate.cert.pem

docker exec vault-pki-demo vault write pki_int/config/urls \
  issuing_certificates="http://127.0.0.1:8200/v1/pki_int/ca" \
  crl_distribution_points="http://127.0.0.1:8200/v1/pki_int/crl" \
  ocsp_servers="http://127.0.0.1:8200/v1/pki_int/ocsp"

# Create a sample role
if [ "$USING_FALLBACK" = "true" ]; then
    docker exec vault-pki-demo vault write pki_int/roles/web-server \
      allowed_domains="example.com" \
      allow_subdomains=true \
      max_ttl=8760h key_type=rsa key_bits=2048 \
      require_cn=true allow_ip_sans=true \
      server_flag=true client_flag=false
else
    docker exec vault-pki-demo vault write pki_int/roles/web-server \
      allowed_domains="example.com" \
      allow_subdomains=true \
      max_ttl=8760h key_type=ml-dsa-65 \
      require_cn=true allow_ip_sans=true \
      server_flag=true client_flag=false
fi

echo "Configuring AppRole for Vault Agent..."
docker exec vault-pki-demo vault auth enable approle || true

docker exec vault-pki-demo sh -c 'vault policy write cert-issuer - <<EOF
path "pki_int/issue/web-server" {
  capabilities = ["create", "update"]
}
EOF'

docker exec vault-pki-demo vault write auth/approle/role/web-server-role \
    policies="cert-issuer" \
    secret_id_ttl=720h \
    token_num_uses=0 \
    token_ttl=1h \
    token_max_ttl=4h \
    secret_id_num_uses=0

mkdir -p ./agent
docker exec vault-pki-demo vault read -format=json auth/approle/role/web-server-role/role-id | jq -r .data.role_id > ./agent/roleid
docker exec vault-pki-demo vault write -format=json -f auth/approle/role/web-server-role/secret-id | jq -r .data.secret_id > ./agent/secretid
chmod 600 ./agent/roleid ./agent/secretid

rm -f intermediate.csr intermediate.cert.pem /tmp/setup-root-err.log

echo "Setup complete! You can issue certificates now."
