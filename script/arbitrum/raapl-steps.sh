#!/usr/bin/env bash
# Reality rAAPL listing + collateral + borrow against test instance A (RETIRED 2026-12-03, POP-102; historical).
#   MODE=fork  (default): anvil fork, dev wallet impersonated, nothing sent to Arbitrum
#   MODE=live           : broadcast to Arbitrum One with the signer from script/arbitrum/signer.sh (GCP KMS / keystore)
# Env: AAPL_PRICE (USD stock price, required), BORROW_USDC (6 dp, default 2000000)
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
export PATH="$HOME/.foundry/bin:$PATH" FOUNDRY_DISABLE_NIGHTLY_WARNING=1
: "${AAPL_PRICE:?AAPL_PRICE required}"
MODE=${MODE:-fork}; BORROW_USDC=${BORROW_USDC:-2000000}
getv() { grep -E "^$1=" .env | head -1 | cut -d= -f2- | tr -d '\r"'"'"' '; }
LIVE="https://arb-mainnet.g.alchemy.com/v2/$(getv ALCHEMY_API_KEY)"
W=0x3CB68a6762041aA05E762814A8791CA9d98E79A0
export ORACLE=0x4651d9C39786fd9e1e0801B5B4a7F4713B410177 ADAPTER=0xE2cCa96ccF150Edd6c64e6963913fBa8804FFbAb
export HUB=0xC008349b206f5457F8Ed9d0FAFAdF2A1A48e31fe ROUTER=0x7d48bbcAf0bD29d67D2864458368Ec02B4B636a7
export ASSET=0xaBa5e0C80e9f58E391214689fB342049C0d31892 ASSETS=0xaBa5e0C80e9f58E391214689fB342049C0d31892
export STOCK_PRICES=$(python3 -c "from decimal import Decimal; print(int(Decimal('$AAPL_PRICE')*10**18))") BORROW_USDC SUB_ID=2
LOGS=/tmp/opencode/raapl-$MODE; mkdir -p $LOGS
if [ "$MODE" = fork ]; then
  anvil --fork-url "$LIVE" --port 8547 --silent >$LOGS/anvil.log 2>&1 & APID=$!; trap 'kill $APID' EXIT
  for _ in $(seq 1 60); do cast chain-id --rpc-url http://127.0.0.1:8547 >/dev/null 2>&1 && break; sleep 1; done
  R=http://127.0.0.1:8547; cast rpc anvil_impersonateAccount $W --rpc-url $R >/dev/null
  SIGN=(--unlocked --sender $W); export FOUNDRY_BROADCAST=$LOGS/broadcast FOUNDRY_CACHE_PATH=$LOGS/cache
else
  R=$LIVE; . "$(dirname "$0")/signer.sh"; live_signer
fi
run() { # name, script, profile
  echo "== $1"
  FOUNDRY_PROFILE=$3 forge script $2 --rpc-url "$R" "${SIGN[@]}" --broadcast --slow >$LOGS/$1.log 2>&1 || { tail -30 $LOGS/$1.log; exit 1; }
  grep -E "listed|escrow|share in USD|sub-account|escrowed|collateral value|debt|SUCCESS" $LOGS/$1.log || true
}
run list script/arbitrum/ListAssetsArb.s.sol default
run collateral script-lending/AddCollateralArb.s.sol arb-lending
export ESCROW=$(grep -oE 'escrow for 0x[0-9a-fA-F]{40} 0x[0-9a-fA-F]{40}' $LOGS/collateral.log | awk '{print $4}')
[ "$MODE" = live ] && export ESCROW=$(python3 -c "
import json; d=json.load(open('broadcast/AddCollateralArb.s.sol/42161/run-latest.json'))
print([t['additionalContracts'][0]['address'] for t in d['transactions'] if t.get('function','').startswith('createProxy')][0])" 2>/dev/null || echo $ESCROW)
echo "escrow: $ESCROW"
[ "$(cast call $ESCROW 'asset()(address)' --rpc-url "$R")" = "$ASSET" ] && [ "$(cast call $HUB 'LTVBorrow(address)(uint16)' $ESCROW --rpc-url "$R")" = 5000 ] \
  || { echo "escrow $ESCROW not confirmed on chain; stopping before borrow"; exit 1; }
run borrow script-lending/EscrowBorrowArb.s.sol arb-lending
