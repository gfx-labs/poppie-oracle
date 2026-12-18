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
#    the same way as the rest, per hubs[0].escrowHook in the manifest), hub LTVs from the name's band; names with a price are seeded and their escrow
#    opened; the rest stay unseeded with a closed escrow until a feed is readable (POP-84).
# 4. CheckConfig on the resulting manifest: a DIFF fails.
# Parameters come from the manifest (C_JSON, default deployments/arbitrum-c.json).
# Env: PRICES_FILE {"<ticker>": "<price18>"} (default: read live now), C_JSON (fork: instance manifest).
# Output: fork deployments/fork/arbitrum-c.json; MODE=live deployments/arbitrum-c.json.
# Gas: about 9 transactions per new name (~600 for 68 names); check the dev wallet's ETH first.
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
MODE=${MODE:-fork} LOGS=${LOGS:-${TMPDIR:-/tmp}/poppie/c-reality-$MODE}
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
out=$(ASSETS=$ASSETS ESCROWS=$ESCROWS PRICES18=$PRICES18 ORACLE=$ORACLE ADAPTER=$ADAPTER ROUTER=$ROUTER HUB=$HUB \
  MANIFEST=${C_JSON:-$MANIFEST_C} FOUNDRY_PROFILE=arb-lending forge script script-lending/ListRealityArb.s.sol --rpc-url "$R" "${FSIGN[@]}" \
  --broadcast --slow 2>&1) || { echo "$out" | tail -40; exit 1; }
grep -E '^ +ESCROW' <<<"$out" | sed 's/^ *//' >"$LOGS/escrows.txt"
echo "  $(wc -l <"$LOGS/escrows.txt") escrows; seeded: $(grep -c ' true$' "$LOGS/escrows.txt")"

if [ "$MODE" = fork ]; then mkdir -p "$(dirname "$FORK_JSON")"; OUT=$FORK_JSON; else OUT=$LOGS/instance-c.json; fi
python3 script/arbitrum/reality-lists.py --instance-out "$OUT" --mode "$MODE" --escrows "$LOGS/escrows.txt" \
  ${C_JSON:+--instance "$C_JSON"}

if [ "$MODE" = fork ]; then CHECKED=$FORK_JSON; else CHECKED=$MANIFEST_C; fi
log "4. CheckConfig on $CHECKED"
check_config "$CHECKED"
