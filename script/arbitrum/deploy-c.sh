#!/usr/bin/env bash
# POP-101: deploy Arbitrum test instance C (audited oracle + adapter, stock Euler, P1/P2, 21 collateral assets).
#   MODE=fork (default): anvil fork of Arbitrum One, dev wallet impersonated; nothing is sent to Arbitrum.
#                        KEEP_ANVIL=1 leaves the fork running (for the lite UI and keeper fork runs).
#   MODE=live          : Arbitrum One, MAINNET_PRIVATE_KEY from .env (human-only: on-chain writes).
# Env:
#   KEEPER       oracle keeper (default: address of KEEPER_PRIVATE_KEY in ../oracleSystem/.env)
#   PRICES_FILE  {"<ticker>": "<price18>"} (default: read live now by script/arbitrum/seed-prices.py)
#   MAX_PRICE_AGE (default 86400: test-only, the v8 feeds price regular hours only)
#   VERIFY       MODE=live: verify on Arbiscan afterwards (default 1; script/arbitrum/verify.sh)
# Output: $LOGS/instance-c.json; MODE=live also writes it into deployments/arbitrum.json as "C-v2".
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
MODE=${MODE:-fork} LOGS=${LOGS:-/tmp/opencode/deploy-c-$MODE}
source script/arbitrum/lib.sh
SYS_ENV=../oracleSystem/.env
if [ -z "${KEEPER:-}" ]; then
  KEEPER=$(cast wallet address --private-key "$(grep '^KEEPER_PRIVATE_KEY=' $SYS_ENV | cut -d= -f2 | tr -d '\r')")
fi
MAX_PRICE_AGE=${MAX_PRICE_AGE:-86400}
chain_init
[ "${KEEP_ANVIL:-0}" = 1 ] && trap - EXIT

log "seed prices"
if [ -z "${PRICES_FILE:-}" ]; then PRICES_FILE=$LOGS/prices.json; python3 script/arbitrum/seed-prices.py --out "$PRICES_FILE"; fi
eval "$(python3 - "$PRICES_FILE" <<'EOF'
import json, sys
a = json.load(open("deployments/arbitrum-c-assets.json"))["assets"]
p = json.load(open(sys.argv[1]))
print("ASSETS=" + ",".join(x["asset"] for x in a))
print("REALITY=" + ",".join("true" if x["issuer"] == "reality" else "false" for x in a))
print("PRICES18=" + ",".join(p[x["ticker"]] for x in a))
EOF
)"
export ASSETS REALITY PRICES18

DEPLOY_BLOCK=$(cast block-number --rpc-url "$R")
log "oracle + adapter (default profile: audited bytecode)"
out=$(KEEPER=$KEEPER MAX_PRICE_AGE=$MAX_PRICE_AGE forge script script/arbitrum/DeployOracleArb.s.sol \
  --rpc-url "$R" "${FSIGN[@]}" --broadcast --slow 2>&1) || { echo "$out" | tail -30; exit 1; }
ORACLE=$(grep -oE 'PoppieEulerOracle: +0x[0-9a-fA-F]{40}' <<<"$out" | grep -oE '0x[0-9a-fA-F]{40}')
ADAPTER=$(grep -oE 'PoppieEulerAdapter: *0x[0-9a-fA-F]{40}' <<<"$out" | grep -oE '0x[0-9a-fA-F]{40}')
echo "  oracle $ORACLE  adapter $ADAPTER  keeper $KEEPER"

log "lending stack, P1/P2, collateral"
out=$(ORACLE=$ORACLE ADAPTER=$ADAPTER FEE_RECEIVER=$AGENT FOUNDRY_PROFILE=arb-lending forge script \
  script-lending/DeployV2Arb.s.sol --rpc-url "$R" "${FSIGN[@]}" --broadcast --slow 2>&1) || { echo "$out" | tail -40; exit 1; }
grep -E '^ +(ADDR|ESCROW)' <<<"$out" | sed 's/^ *//' >"$LOGS/addresses.txt"
cat "$LOGS/addresses.txt"

python3 - "$LOGS" "$MODE" "$ORACLE" "$ADAPTER" "$KEEPER" "$MAX_PRICE_AGE" "$(git rev-parse --short HEAD)" "$DEPLOY_BLOCK" <<'EOF'
import json, sys, datetime
logs, mode, oracle, adapter, keeper, mpa, commit, block = sys.argv[1:]
a = {x["asset"].lower(): x for x in json.load(open("deployments/arbitrum-c-assets.json"))["assets"]}
inst = {
  "design": "v2: audited oracle + adapter, stock Euler, P1 HubGuard on the hub, P2 EscrowGuard on every escrow (role-based, fa022f1+); no P3-P5 (D19)",
  "deployedAt": datetime.date.today().isoformat(), "deployBlock": int(block), "commit": commit, "mode": mode,
  "status": "active",
  "roles": {"oracleAdmin": "devWallet", "oracleKeeper": keeper, "adapterAdmin": "devWallet", "routerGovernor": "devWallet",
            "vaultGovernor": "devWallet", "interestFeeReceiver": "devWallet", "originationFeeReceiver": "okuAgent",
            "P1": {"DEFAULT_ADMIN_ROLE": "devWallet", "GUARDIAN_ROLE": "devWallet", "DENYLISTER_ROLE": "devWallet"},
            "P2": {"DEFAULT_ADMIN_ROLE": "devWallet", "GUARDIAN_ROLE": "devWallet", "SCHEDULER_ROLE": "devWallet", "DENYLISTER_ROLE": "devWallet",
                   "groups": {"backed": "0x0000000000000000000000000000000000000001", "reality": "0x0000000000000000000000000000000000000002"}}},
  "params": {"P1": {"maxFeeBps": 100, "feeBps": 50, "limitUsdc6": 10000000, "limitWindowSec": 3600, "flash": "off", "maxPauseSec": 86400, "hookOps": 20579},
             "P2": {"maxWindowSec": 3600, "maxWindowsPerDay": 3, "maxPauseSec": 86400, "hookOps": 63, "skimDisabled": "all escrows"},
             "oracle": {"maxPriceAge": int(mpa), "anchorWindow": 86400, "breakerBps": 2000, "cumCapBps": 3000},
             "hub": {"supplyCapUsdc": 1000, "borrowCapUsdc": 500, "borrowLtv": 5000, "liqLtv": 6000, "maxLiqDiscountBps": 1500, "interestFeeBps": 1000},
             "escrow": {"supplyCapTokens": 10}},
  "oracle": oracle, "adapter": adapter,
}
names = {"usdcUsdOracle": "usdcUsdOracle", "router": "router", "irm": "irm", "hub": "hub", "P1_HubGuard": "P1_HubGuard", "P2_EscrowGuard": "P2_EscrowGuard"}
inst["escrows"], inst["collateral"] = {}, []
for line in open(f"{logs}/addresses.txt"):
    p = line.split()
    if p[0] == "ADDR" and p[1] in names: inst[names[p[1]]] = p[2]
    if p[0] == "ESCROW":
        x = a[p[1].lower()]
        inst["escrows"][x["symbol"]] = p[2]
        inst["collateral"].append({**x, "escrow": p[2]})
json.dump(inst, open(f"{logs}/instance-c.json", "w"), indent=2)
if mode == "live":
    d = json.load(open("deployments/arbitrum.json"))
    d["instances"]["C-v2"] = inst
    json.dump(d, open("deployments/arbitrum.json", "w"), indent=2)
    print("wrote deployments/arbitrum.json C-v2")
print(f"wrote {logs}/instance-c.json")
EOF
if [ "$MODE" = live ] && [ "${VERIFY:-1}" = 1 ]; then
  log "verify on Arbiscan"
  sleep 20 # let the explorer index the new contracts
  script/arbitrum/verify.sh || echo "verification incomplete: re-run script/arbitrum/verify.sh"
fi
[ "${KEEP_ANVIL:-0}" = 1 ] && [ "$MODE" = fork ] && echo "anvil fork left running: $R (pid $APID)"
exit 0
