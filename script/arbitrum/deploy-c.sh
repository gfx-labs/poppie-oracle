#!/usr/bin/env bash
# POP-101/POP-98: deploy Arbitrum test instance C (audited oracle + adapter, stock Euler, P1; P2 only if the manifest has a p2 block), Reality only:
# every rToken in deployments/arbitrum-reality-assets.json (coverage only). Names without a readable feed are
# listed unseeded with a closed escrow; rerun script/arbitrum/c-reality-only.sh to seed them later.
#   MODE=fork (default): anvil fork of Arbitrum One, dev wallet impersonated; nothing is sent to Arbitrum.
#                        KEEP_ANVIL=1 leaves the fork running (for the lite UI and keeper fork runs).
#   MODE=live          : Arbitrum One, signer from signer.sh (GCP KMS / keystore) (human-only: on-chain writes).
# Env:
#   KEEPER       oracle keeper. Required for MODE=live (the KMS keeper address: oracleSystem
#                `go run ./cmd/keeper-address`). MODE=fork defaults to KEEPER_PRIVATE_KEY in ../oracleSystem/.env.
#   PRICES_FILE  {"<ticker>": "<price18>"} (default: read live now by script/arbitrum/seed-prices.py)
#   VERIFY       MODE=live: verify on Arbiscan afterwards (default 1; script/arbitrum/verify.sh)
# Every parameter (oracle ages, fees, caps, LTVs, ...) comes from the committed manifest deployments/arbitrum-c.json
# (script/arbitrum/manifest.py, MANIFEST for the forge scripts); only the new addresses are fed through env.
# Output: a manifest = the committed one with the new addresses filled in: fork deployments/fork/arbitrum-c.json (C_JSON for the
#         follow-on scripts, printed at the end), live deployments/arbitrum-c.json. The run ends with CheckConfig on it: a DIFF fails.
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
MODE=${MODE:-fork} LOGS=${LOGS:-${TMPDIR:-/tmp}/poppie/deploy-c-$MODE}
source script/arbitrum/lib.sh
SYS_ENV=../oracleSystem/.env
if [ -z "${KEEPER:-}" ]; then
  [ "$MODE" = live ] && { echo "MODE=live needs KEEPER (the KMS keeper address)" >&2; exit 1; }
  KEEPER=$(cast wallet address --private-key "$(grep '^KEEPER_PRIVATE_KEY=' $SYS_ENV | cut -d= -f2 | tr -d '\r')")
fi
export MANIFEST=$MANIFEST_C
mget() { python3 script/arbitrum/manifest.py get "$MANIFEST" "$1"; }
MAX_PRICE_AGE=$(mget oracle.maxPriceAge) ANCHOR_WINDOW=$(mget oracle.anchorWindow)
chain_init
[ "${KEEP_ANVIL:-0}" = 1 ] && trap - EXIT

log "seed prices"
if [ -z "${PRICES_FILE:-}" ]; then PRICES_FILE=$LOGS/prices.json; python3 script/arbitrum/seed-prices.py --out "$PRICES_FILE"; fi

DEPLOY_BLOCK=$(cast block-number --rpc-url "$R")
log "oracle + adapter (default profile: audited bytecode)"
out=$(KEEPER=$KEEPER MAX_PRICE_AGE=$MAX_PRICE_AGE ANCHOR_WINDOW=$ANCHOR_WINDOW forge script script/arbitrum/DeployOracleArb.s.sol \
  --rpc-url "$R" "${FSIGN[@]}" --broadcast --slow 2>&1) || { echo "$out" | tail -30; exit 1; }
ORACLE=$(grep -oE 'PoppieEulerOracle: +0x[0-9a-fA-F]{40}' <<<"$out" | grep -oE '0x[0-9a-fA-F]{40}')
ADAPTER=$(grep -oE 'PoppieEulerAdapter: *0x[0-9a-fA-F]{40}' <<<"$out" | grep -oE '0x[0-9a-fA-F]{40}')
echo "  oracle $ORACLE  adapter $ADAPTER  keeper $KEEPER"

log "lending stack, guards"
out=$(ORACLE=$ORACLE ADAPTER=$ADAPTER FOUNDRY_PROFILE=arb-lending forge script \
  script-lending/DeployV2Arb.s.sol --rpc-url "$R" "${FSIGN[@]}" --broadcast --slow 2>&1) || { echo "$out" | tail -40; exit 1; }
grep -E '^ +ADDR' <<<"$out" | sed 's/^ *//' >"$LOGS/addresses.txt"
cat "$LOGS/addresses.txt"
addr() { awk -v k="$1" '$1=="ADDR" && $2==k {print $3}' "$LOGS/addresses.txt"; }
ROUTER=$(addr router) HUB=$(addr hub)

log "Reality collateral"
python3 script/arbitrum/reality-lists.py --fresh --prices "$PRICES_FILE" >"$LOGS/lists.env"
source "$LOGS/lists.env"
out=$(ASSETS=$ASSETS ESCROWS=$ESCROWS PRICES18=$PRICES18 ORACLE=$ORACLE ADAPTER=$ADAPTER ROUTER=$ROUTER HUB=$HUB \
  FOUNDRY_PROFILE=arb-lending forge script script-lending/ListRealityArb.s.sol --rpc-url "$R" "${FSIGN[@]}" \
  --broadcast --slow 2>&1) || { echo "$out" | tail -40; exit 1; }
grep -E '^ +ESCROW' <<<"$out" | sed 's/^ *//' >"$LOGS/escrows.txt"
echo "  $(wc -l <"$LOGS/escrows.txt") escrows; seeded: $(grep -c ' true$' "$LOGS/escrows.txt")"

if [ "$MODE" = fork ]; then mkdir -p "$(dirname "$FORK_JSON")"; OUT=$FORK_JSON; else OUT=$LOGS/instance-c.json; fi # live: the script also writes $MANIFEST_C
python3 script/arbitrum/reality-lists.py --instance-out "$OUT" --mode "$MODE" --escrows "$LOGS/escrows.txt" \
  --new "$LOGS/addresses.txt" --oracle "$ORACLE" --adapter "$ADAPTER" --keeper "$KEEPER" \
  --commit "$(git rev-parse --short HEAD)" --deploy-block "$DEPLOY_BLOCK"
if [ "$MODE" = fork ]; then export C_JSON=$FORK_JSON; echo "C_JSON=$C_JSON"; CHECKED=$FORK_JSON; else CHECKED=$MANIFEST_C; fi

log "CheckConfig on $CHECKED"
check_config "$CHECKED" || exit 1
if [ "$MODE" = live ] && [ "${VERIFY:-1}" = 1 ]; then
  log "verify on Arbiscan"
  sleep 20 # let the explorer index the new contracts
  script/arbitrum/verify.sh || echo "verification incomplete: re-run script/arbitrum/verify.sh"
fi
[ "${KEEP_ANVIL:-0}" = 1 ] && [ "$MODE" = fork ] && echo "anvil fork left running: $R (pid $APID)"
exit 0
