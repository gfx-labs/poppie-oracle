#!/usr/bin/env bash
# POP-98: make test instance C Reality-only and list every covered Reality rToken.
#   MODE=fork (default): anvil fork of Arbitrum One, dev wallet impersonated; nothing is sent to Arbitrum.
#   MODE=live          : Arbitrum One, signer from signer.sh (GCP KMS / keystore) (human-only: on-chain writes).
# Idempotent: rerun after Chainlink entitles more feeds to seed the names that were listed unseeded.
#
# 1. Retire Backed, and any Reality name dropped from the asset list (its "excluded" reason; rUSO, a PTP
#    Reality never trades, RE-21): caps 0 on their escrows and their oracle assets paused
#    (withdrawals and repays stay open; deposits, borrows and pricing stop).
# 2. Seed prices for every Reality asset the dev keys can read (script/arbitrum/seed-prices.py).
# 3. List every rToken in deployments/arbitrum-reality-assets.json (coverage less excluded tickers, 83 names) with
#    script-lending/ListRealityArb.s.sol: new names get oracle config, adapter base, route, escrow (skim blocked
#    the same way as the rest: P2 in stage S0, the stock hook config in S1), hub LTV; names with a price are seeded and their escrow opened; the rest stay unseeded
#    with a closed escrow until a feed is readable (POP-84).
# Env: PRICES_FILE {"<ticker>": "<price18>"} (default: read live now), C_JSON (fork: instance JSON).
# Output: $LOGS/instance-c.json; MODE=live also writes deployments/arbitrum.json "C-v2".
# Gas: about 9 transactions per new name (~600 for 68 names); check the dev wallet's ETH first.
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
MODE=${MODE:-fork} LOGS=${LOGS:-/tmp/opencode/c-reality-$MODE}
source script/arbitrum/lib.sh
chain_init
load_instance C
ZCAP=1
if [ "$MODE" = fork ]; then cast rpc anvil_setBalance $W 0xDE0B6B3A7640000 --rpc-url $R >/dev/null; fi # fork: gas is free
echo "dev wallet ETH: $(cast balance -e $W --rpc-url $R)"

eval "$(python3 script/arbitrum/reality-lists.py --retire ${C_JSON:+--instance "$C_JSON"})"

log "1. retire Backed and dropped Reality names ($RETIRE_NAMES)"
for e in $RETIRE_ESCROWS; do
  if [ "$(cast call $e 'caps()(uint16,uint16)' --rpc-url $R | tr '\n' ' ')" != "$ZCAP $ZCAP " ]; then
    send B1 "caps 0 on retired escrow $e" $e 'setCaps(uint16,uint16)' $ZCAP $ZCAP
  fi
done
# Pause only the oracle assets not paused yet (Backed since 12-07; a newly dropped name is not).
unpaused=""
for x in ${RETIRE_ASSETS//,/ }; do
  if [ "$(cast call $ORACLE 'getAssetConfig(address)((bool,bool,uint16,uint16,uint40,uint40,uint128,uint128,uint40))' $x --rpc-url $R | cut -d, -f2 | tr -d ' ')" != true ]; then
    unpaused="${unpaused:+$unpaused,}$x"
  fi
done
if [ -n "$unpaused" ]; then
  send B2 "pause retired oracle assets" $ORACLE 'pauseAssets(address[])' "[$unpaused]"
else
  echo "  skip: retired oracle assets already paused"
fi

log "2. seed prices"
if [ -z "${PRICES_FILE:-}" ]; then PRICES_FILE=$LOGS/prices.json; python3 script/arbitrum/seed-prices.py --out "$PRICES_FILE"; fi

log "3. list Reality assets"
python3 script/arbitrum/reality-lists.py --prices "$PRICES_FILE" ${C_JSON:+--instance "$C_JSON"} >"$LOGS/lists.env"
source "$LOGS/lists.env"
# Keep new escrows in the instance's stage (c-stage.sh): P2 hook (S0) or the stock skim block (S1).
ht=$(cast call $E_RAAPL 'hookConfig()(address,uint32)' --rpc-url $R | head -1)
if [ "${ht,,}" = "${ZERO,,}" ]; then HOOK_MODE=stock; else HOOK_MODE=p2; fi
echo "  escrow hook mode: $HOOK_MODE (from the rAAPL escrow)"
export ASSETS ESCROWS PRICES18 ORACLE ADAPTER ROUTER HUB P2 HOOK_MODE
out=$(FOUNDRY_PROFILE=arb-lending forge script script-lending/ListRealityArb.s.sol --rpc-url "$R" "${FSIGN[@]}" \
  --broadcast --slow 2>&1) || { echo "$out" | tail -40; exit 1; }
grep -E '^ +ESCROW' <<<"$out" | sed 's/^ *//' >"$LOGS/escrows.txt"
echo "  $(wc -l <"$LOGS/escrows.txt") escrows; seeded: $(grep -c ' true$' "$LOGS/escrows.txt")"

python3 script/arbitrum/reality-lists.py --instance-out "$LOGS/instance-c.json" --mode "$MODE" --escrows "$LOGS/escrows.txt" \
  ${C_JSON:+--instance "$C_JSON"}
