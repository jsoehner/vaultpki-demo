#!/bin/sh
set -e
umask 077

export VAULT_ADDR="http://vault:8200"

echo "Waiting for Vault to start..."
MAX_RETRIES=30
RETRY_COUNT=0
until vault status -format=json 2>/dev/null || [ $? -eq 2 ]; do
  RETRY_COUNT=$((RETRY_COUNT + 1))
  if [ "$RETRY_COUNT" -ge "$MAX_RETRIES" ]; then
    echo "Error: Timed out waiting for Vault after ${MAX_RETRIES}s."
    exit 1
  fi
  echo "Vault is not ready yet. Retrying (${RETRY_COUNT}/${MAX_RETRIES})..."
  sleep 1
done

# Check if initialized
if vault status -format=json | grep -q '"initialized": true'; then
    echo "Vault is already initialized."
    # Check if sealed
    if vault status -format=json | grep -q '"sealed": true'; then
        echo "Vault is sealed. Attempting to unseal..."
        
        # Priority 1: Environment Variable
        # Priority 2: File fallback
        UNSEAL_KEY=${UNSEAL_KEY:-""}
        if [ -z "$UNSEAL_KEY" ]; then
            if [ -f "/vault/config/vault-keys.txt" ]; then
                UNSEAL_KEY=$(grep "UNSEAL_KEY=" /vault/config/vault-keys.txt | cut -d'=' -f2- | tr -d '\r')
            elif [ -f "/vault/vault-keys.txt" ]; then
                UNSEAL_KEY=$(grep "UNSEAL_KEY=" /vault/vault-keys.txt | cut -d'=' -f2- | tr -d '\r')
            fi
        fi

        if [ -n "$UNSEAL_KEY" ]; then
            vault operator unseal "$UNSEAL_KEY"
            echo "Vault unsealed successfully."
        else
            echo "Error: UNSEAL_KEY not found in environment or files."
            exit 1
        fi
    else
        echo "Vault is already unsealed."
    fi
else
    echo "Initializing Vault..."
    INIT_OUT=$(vault operator init -key-shares=1 -key-threshold=1)
    UNSEAL_KEY=$(echo "$INIT_OUT" | grep "Unseal Key 1:" | awk '{print $NF}')
    ROOT_TOKEN=$(echo "$INIT_OUT" | grep "Initial Root Token:" | awk '{print $NF}')

    # Avoid leaking root credentials to container logs or disk by default (CWE-312 / CWE-532)
    if [ "${VAULT_DEMO_PRINT_KEYS:-false}" = "true" ]; then
        echo "--- VAULT INITIALIZATION DATA (OPT-IN DEMO MODE) ---"
        echo "UNSEAL_KEY=$UNSEAL_KEY"
        echo "ROOT_TOKEN=$ROOT_TOKEN"
        echo "----------------------------------------------------"
    else
        echo "Vault initialized. Root credentials suppressed from logs (set VAULT_DEMO_PRINT_KEYS=true for local debugging)."
    fi

    # Persist keys only when explicitly requested, with owner-only permissions
    if [ "${VAULT_PERSIST_KEYS:-false}" = "true" ]; then
        printf 'UNSEAL_KEY=%s\nROOT_TOKEN=%s\n' "$UNSEAL_KEY" "$ROOT_TOKEN" > /vault/config/vault-keys.txt
        chmod 600 /vault/config/vault-keys.txt 2>/dev/null || true
    fi

    echo "Unsealing Vault..."
    vault operator unseal "$UNSEAL_KEY"

    echo "Waiting for Vault Raft node to become active..."
    ACTIVE_RETRIES=0
    until vault status -format=json 2>/dev/null | grep -q '"is_self": true'; do
        ACTIVE_RETRIES=$((ACTIVE_RETRIES + 1))
        if [ "$ACTIVE_RETRIES" -ge 30 ]; then
            echo "Error: Timed out waiting for Vault Raft node to become active."
            exit 1
        fi
        sleep 1
    done

    echo "Logging in..."
    vault login "$ROOT_TOKEN"

    echo "Configuring PKI (mode: ${PKI_ROOT_MODE:-internal})..."
    PKI_ROOT_MODE="${PKI_ROOT_MODE:-internal}"

    if [ "$PKI_ROOT_MODE" = "external-hsm" ]; then
        echo "External HSM Root CA mode enabled: Vault will NOT create a pki/ root mount."
        mkdir -p /vault/ceremony

        # Enable Intermediate CA ONLY (no Root CA private key in Vault)
        vault secrets enable -path=pki_int pki || true
        vault secrets tune -max-lease-ttl=43800h pki_int || true

        # Generate ECC P-384 Intermediate CSR to be signed externally by the Identiv SmartCard-HSM
        vault write -field=csr pki_int/intermediate/generate/internal \
          common_name="My Organization Intermediate CA" \
          issuer_name="intermediate-2026" \
          key_type=ec key_bits=384 > /vault/ceremony/intermediate.csr
        chmod 644 /vault/ceremony/intermediate.csr 2>/dev/null || true

        # Issue a short-lived, least-privilege ceremony token so the host script can
        # import the HSM-signed bundle without persisting or requiring the Vault Root Token
        vault policy write hsm-ceremony - <<EOF
path "pki_int/intermediate/set-signed" {
  capabilities = ["create", "update"]
}
path "pki_int/config/urls" {
  capabilities = ["create", "update"]
}
path "pki_int/roles/web-server" {
  capabilities = ["create", "update"]
}
EOF
        vault token create -field=token -policy=hsm-ceremony -ttl=15m -use-limit=5 > /vault/ceremony/ceremony-token
        chmod 600 /vault/ceremony/ceremony-token 2>/dev/null || true
    else
        # Enable internal Root CA (default zero-hardware demo mode)
        vault secrets enable -path=pki pki || true
        vault secrets tune -max-lease-ttl=87600h pki || true

        # Try generating ML-DSA-65 Root CA, fall back to RSA 4096 if unsupported
        USING_FALLBACK=false
        if ! vault write pki/root/generate/internal \
          common_name="My Organization Root CA" \
          issuer_name="root-2026" \
          ttl=87600h key_type=ml-dsa-65 2>/tmp/vault-root-err.log; then
            if grep -q "unsupported" /tmp/vault-root-err.log || grep -q "invalid" /tmp/vault-root-err.log || grep -q "Error" /tmp/vault-root-err.log; then
                echo "ML-DSA-65 key type is not supported by this Vault instance. Falling back to RSA 4096..."
                vault write pki/root/generate/internal \
                  common_name="My Organization Root CA" \
                  issuer_name="root-2026" \
                  ttl=87600h key_type=rsa key_bits=4096
                USING_FALLBACK=true
            else
                cat /tmp/vault-root-err.log
                exit 1
            fi
        fi

        vault write pki/config/urls \
          issuing_certificates="http://vault:8200/v1/pki/ca" \
          crl_distribution_points="http://vault:8200/v1/pki/crl"

        # Enable Intermediate CA
        vault secrets enable -path=pki_int pki || true
        vault secrets tune -max-lease-ttl=43800h pki_int || true

        # Generate CSR (using ML-DSA-65 or RSA depending on fallback)
        if [ "$USING_FALLBACK" = "true" ]; then
            vault write -field=csr pki_int/intermediate/generate/internal \
              common_name="My Organization Intermediate CA" \
              issuer_name="intermediate-2026" \
              key_type=rsa key_bits=4096 > /tmp/intermediate.csr
        else
            vault write -field=csr pki_int/intermediate/generate/internal \
              common_name="My Organization Intermediate CA" \
              issuer_name="intermediate-2026" \
              key_type=ml-dsa-65 > /tmp/intermediate.csr
        fi

        # Sign Intermediate CA
        vault write -field=certificate pki/root/sign-intermediate \
          csr=@/tmp/intermediate.csr \
          format=pem_bundle \
          ttl=43800h > /tmp/intermediate.cert.pem

        # Set Signed
        vault write pki_int/intermediate/set-signed certificate=@/tmp/intermediate.cert.pem

        vault write pki_int/config/urls \
          issuing_certificates="http://vault:8200/v1/pki_int/ca" \
          crl_distribution_points="http://vault:8200/v1/pki_int/crl" \
          ocsp_servers="http://vault:8200/v1/pki_int/ocsp"

        # Create role
        if [ "$USING_FALLBACK" = "true" ]; then
            vault write pki_int/roles/web-server \
              allowed_domains="example.com" \
              allow_subdomains=true \
              max_ttl=8760h key_type=rsa key_bits=2048 \
              require_cn=true allow_ip_sans=true \
              server_flag=true client_flag=false
        else
            vault write pki_int/roles/web-server \
              allowed_domains="example.com" \
              allow_subdomains=true \
              max_ttl=8760h key_type=ml-dsa-65 \
              require_cn=true allow_ip_sans=true \
              server_flag=true client_flag=false
        fi
    fi

    echo "Configuring AppRole for Vault Agent..."
    vault auth enable approle || true

    vault policy write cert-issuer - <<EOF
path "pki_int/issue/web-server" {
  capabilities = ["create", "update"]
}
EOF

    vault write auth/approle/role/web-server-role \
        policies="cert-issuer" \
        secret_id_ttl=720h \
        token_num_uses=0 \
        token_ttl=1h \
        token_max_ttl=4h \
        secret_id_num_uses=0

    # Write role-id and secret-id with owner-only permissions
    vault read -field=role_id auth/approle/role/web-server-role/role-id > /vault/agent/roleid
    vault write -f -field=secret_id auth/approle/role/web-server-role/secret-id > /vault/agent/secretid
    chmod 600 /vault/agent/roleid /vault/agent/secretid 2>/dev/null || true

    # Clean up temporary artifacts
    rm -f /tmp/intermediate.csr /tmp/intermediate.cert.pem /tmp/vault-root-err.log

    if [ "$PKI_ROOT_MODE" = "external-hsm" ]; then
        echo "External HSM ceremony required: intermediate CSR exported to /vault/ceremony/intermediate.csr"
    else
        echo "PKI setup complete!"
    fi
fi
