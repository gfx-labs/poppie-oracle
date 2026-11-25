#!/usr/bin/env bash
# Quote-only Enso route lookup on Arbitrum (no transaction is signed or sent).
# Reads ENSO_API_KEY from .env without printing it; the key is passed to curl through
# a file descriptor, so it does not appear in the process list or output.
#
#   script/arbitrum/enso-route.sh <tokenIn> <tokenOut> <amountIn (base units)> [fromAddress]
#   e.g. USDC -> AAPLx token, $5:
#   script/arbitrum/enso-route.sh 0xaf88d065e77c8cC2239327C5EDb3A432268e5831 0x9d275685dC284C8eB1C79f6ABA7a63Dc75ec890a 5000000
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
IN=$1 OUT=$2 AMT=$3
FROM=${4:-0x3CB68a6762041aA05E762814A8791CA9d98E79A0}
KEY=$(grep -E '^ENSO_API_KEY=' .env | head -1 | cut -d= -f2- | tr -d '\r"'"'"' ')
[ -n "$KEY" ] || { echo "ENSO_API_KEY not set in .env" >&2; exit 2; }
URL="https://api.enso.build/api/v1/shortcuts/route?chainId=42161&fromAddress=$FROM&receiver=$FROM&spender=$FROM&tokenIn=$IN&tokenOut=$OUT&amountIn=$AMT&slippage=300&routingStrategy=router"
curl -sS --max-time 60 -H @<(printf 'Authorization: Bearer %s\n' "$KEY") "$URL"
