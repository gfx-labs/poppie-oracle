# Live signer selection for the Arbitrum runners (POP-110): no raw keys by default.
# Source, then call live_signer; it sets SIGN (cast send) and FSIGN (forge script).
#   GCP KMS:  GCP_PROJECT_ID, GCP_LOCATION, GCP_KEY_RING, GCP_KEY_NAME, GCP_KEY_VERSION (HSM secp256k1)
#   keystore: ETH_KEYSTORE_ACCOUNT=<name from `cast wallet import`>
#   legacy:   ALLOW_ENV_KEY=1 reads MAINNET_PRIVATE_KEY from .env (test instances only; rotate after use)
live_signer() {
  if [ -n "${GCP_KEY_NAME:-}" ]; then
    SIGN=(--gcp); FSIGN=(--gcp)
  elif [ -n "${ETH_KEYSTORE_ACCOUNT:-}" ]; then
    SIGN=(--account "$ETH_KEYSTORE_ACCOUNT"); FSIGN=(--account "$ETH_KEYSTORE_ACCOUNT")
  elif [ "${ALLOW_ENV_KEY:-}" = 1 ]; then
    echo "WARNING: signing with MAINNET_PRIVATE_KEY from .env (ALLOW_ENV_KEY=1)" >&2
    local k; k="$(grep -E '^MAINNET_PRIVATE_KEY=' .env | head -1 | cut -d= -f2- | tr -d '\r"'"'"' ')"
    SIGN=(--private-key "$k"); FSIGN=(--private-key "$k")
  else
    echo "live mode needs a signer: set GCP_KEY_NAME (+GCP_*), ETH_KEYSTORE_ACCOUNT, or ALLOW_ENV_KEY=1" >&2
    return 1
  fi
}
