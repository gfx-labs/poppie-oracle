#!/usr/bin/env bash
# Reality split rehearsal, step 1: build the rehearsal stack on a LOCAL anvil fork of Arbitrum and
# record every transaction, so it can be replayed onto a Tenderly VNet forked at the same block
# (reality-rehearsal-replay.py) with one RPC call per transaction. Running forge scripts directly
# against a VNet spends the plan's RPC quota on simulation reads.
#
# The stack (docs/arbitrumTest/RealitySplitRehearsal.md):
#   - rMOCK: a new rToken created through Reality's own factory by Reality's action creator
#     (impersonated): real beacon, real implementation, real action registry. 10 rMOCK minted to
#     the borrower through Reality's minter contract (impersonated).
#   - PoppieEulerOracle + adapter (keeper = KEEPER), rMOCK listed at STOCK_PRICE x uiMultiplier.
#   - USDC hub + rMOCK escrow (DeployLendingArb), escrow skim disabled with the stock hook config.
#   - Lender supplies USDC; borrower escrows 10 rMOCK and borrows BORROW_USDC; liquidator funded.
#
#   KEYS=keys.env OUT=/tmp/opencode/rehearsal FORK_BLOCK=529222945 script/arbitrum/reality-rehearsal-setup.sh
#
# KEYS holds throwaway keys (DEPLOYER_PK, BORROWER_PK, LENDER_PK, LIQUIDATOR_PK and their
# addresses, KEEPER). Never a real key: everything here is fork-only.
set -euo pipefail
cd "$(dirname "$0")/../.."
export PATH="$HOME/.foundry/bin:$PATH" FOUNDRY_DISABLE_NIGHTLY_WARNING=1
: "${KEYS:?KEYS required}" "${OUT:?OUT required}" "${FORK_BLOCK:?FORK_BLOCK required}"
# shellcheck disable=SC1090
. "$KEYS"
getv() { grep -E "^$1=" .env | head -1 | cut -d= -f2- | tr -d '\r"'"'"' '; }
UP="https://arb-mainnet.g.alchemy.com/v2/$(getv ALCHEMY_API_KEY)"
PORT=${ANVIL_PORT:-8620}
R=http://127.0.0.1:$PORT
mkdir -p "$OUT"
export FOUNDRY_BROADCAST="$OUT/broadcast" FOUNDRY_CACHE_PATH="$OUT/cache"

CREATOR=0xdf8f9E822C2A70A175344c6E916202f9dDDaC62B   # Reality action creator (EOA)
FACTORY=0x1035e74c605d3676745f20516df30555415a6163   # Reality token factory, createToken(string,string,uint256)
MINTER=0x129Ea4DDb91C836f89Dfa9EF8102F9E505DFC4ba    # Reality minter contract
USDC=0xaf88d065e77c8cC2239327C5EDb3A432268e5831
USDC_WHALE=0x2Df1c51E09aECF9cacB7bc98cB1742757f163dF7
EVC=0x6302ef0F34100CDDFb5489fbcB6eE1AA95CD1066
STOCK_PRICE=${STOCK_PRICE:-280}       # AAPL, USD (rehearsal price; vendor-emu serves the same)
BORROW_USDC=${BORROW_USDC:-1300}
OP_SKIM=32                            # EVK OP_SKIM = 1 << 5

anvil --fork-url "$UP" --fork-block-number "$FORK_BLOCK" --port "$PORT" --silent --no-rate-limit >"$OUT/anvil.log" 2>&1 &
APID=$!; trap 'kill $APID 2>/dev/null' EXIT
for _ in $(seq 1 60); do cast chain-id --rpc-url $R >/dev/null 2>&1 && break; sleep 1; done

as() { # ADDR to sig args...: send as an impersonated account
  local who=$1; shift
  cast rpc anvil_impersonateAccount "$who" --rpc-url $R >/dev/null
  cast send --unlocked --from "$who" "$@" --rpc-url $R --json | python3 -c 'import json,sys; r=json.load(sys.stdin); assert r["status"]=="0x1", r["transactionHash"]; print(r["transactionHash"])'
}
key() { # PK to sig args...
  local pk=$1; shift
  cast send --private-key "$pk" "$@" --rpc-url $R --json | python3 -c 'import json,sys; r=json.load(sys.stdin); assert r["status"]=="0x1", r["transactionHash"]'
}
c() { cast call "$@" --rpc-url $R | head -1 | cut -d' ' -f1; }

# Native balances are state edits, not transactions: replayed with tenderly_setBalance.
FUND=("$DEPLOYER" "$KEEPER" "$LENDER" "$BORROWER" "$LIQUIDATOR" "$CREATOR" "$MINTER" "$USDC_WHALE")
for a in "${FUND[@]}"; do cast rpc anvil_setBalance "$a" 0x56BC75E2D63100000 --rpc-url $R >/dev/null; done
printf '%s\n' "${FUND[@]}" >"$OUT/fund.txt"
START=$(cast block-number --rpc-url $R)

echo "== rMOCK through Reality's factory"
H=$(as $CREATOR $FACTORY "createToken(string,string,uint256)" "Mock Rehearsal Token (Reality Tokenized)" rMOCK 1000000000000000000)
RMOCK=$(cast receipt "$H" --rpc-url $R --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["logs"][0]["address"])')
as $MINTER "$RMOCK" "mint(address,uint256)" "$BORROWER" 10000000000000000000 >/dev/null
[ "$(c "$RMOCK" 'uiMultiplier()(uint256)')" = 1000000000000000000 ]
[ "$(c "$RMOCK" 0x7b377df0)" = 0x000000000000000000000000d01f8aa971a3f4d13d52299bdd30225b1d7f40f1 ]
echo "   rMOCK $RMOCK"

echo "== oracle, adapter, listing"
KEEPER=$KEEPER MAX_PRICE_AGE=${MAX_PRICE_AGE:-600} forge script script/arbitrum/DeployOracleArb.s.sol \
  --rpc-url $R --private-key "$DEPLOYER_PK" --broadcast >"$OUT/deploy-oracle.log" 2>&1
read -r ORACLE ADAPTER < <(python3 - "$OUT/broadcast/DeployOracleArb.s.sol/42161/run-latest.json" <<'EOF'
import json, sys
t = json.load(open(sys.argv[1]))["transactions"]
print(*[x["contractAddress"] for x in t if x["transactionType"] == "CREATE"])
EOF
)
ORACLE=$ORACLE ADAPTER=$ADAPTER ASSETS=$RMOCK STOCK_PRICES="${STOCK_PRICE}000000000000000000" BREAKER_BPS=2000 \
  forge script script/arbitrum/ListAssetsArb.s.sol --rpc-url $R --private-key "$DEPLOYER_PK" --broadcast >"$OUT/list.log" 2>&1

echo "== hub, escrow"
FOUNDRY_PROFILE=arb-lending ADAPTER=$ADAPTER COLLATERALS=$RMOCK HUB_SUPPLY_CAP_USDC=10000 HUB_BORROW_CAP_USDC=5000 \
  ESCROW_CAP_SHARES=100 forge script script-lending/DeployLendingArb.s.sol --rpc-url $R --private-key "$DEPLOYER_PK" \
  --broadcast >"$OUT/deploy-lending.log" 2>&1
read -r ROUTER HUB ESCROW < <(sed -n 's/.*EulerRouter: *\(0x[0-9a-fA-F]*\).*/R \1/p; s/.*USDC hub: *\(0x[0-9a-fA-F]*\).*/H \1/p; s/.*escrow for 0x[0-9a-fA-F]* \(0x[0-9a-fA-F]*\).*/E \1/p' "$OUT/deploy-lending.log" | awk '{printf "%s ", $2} END {print ""}')
# Reality listing rule: skim disabled on the escrow (stock EVK: hooked op + zero target reverts).
key "$DEPLOYER_PK" "$ESCROW" "setHookConfig(address,uint32)" 0x0000000000000000000000000000000000000000 $OP_SKIM

echo "== lender, borrower, liquidator"
as $USDC_WHALE $USDC "transfer(address,uint256)" "$LENDER" 5000000000 >/dev/null
as $USDC_WHALE $USDC "transfer(address,uint256)" "$LIQUIDATOR" 2000000000 >/dev/null
key "$LENDER_PK" $USDC "approve(address,uint256)" "$HUB" 5000000000
key "$LENDER_PK" "$HUB" "deposit(uint256,address)" 5000000000 "$LENDER"
SUB=$(python3 -c "print('0x%040x' % (int('$BORROWER',16) ^ 2))")
key "$BORROWER_PK" "$RMOCK" "approve(address,uint256)" "$ESCROW" 10000000000000000000
key "$BORROWER_PK" "$ESCROW" "deposit(uint256,address)" 10000000000000000000 "$SUB"
key "$BORROWER_PK" $EVC "batch((address,address,uint256,bytes)[])" \
  "[($EVC,0x0000000000000000000000000000000000000000,0,$(cast calldata 'enableCollateral(address,address)' "$SUB" "$ESCROW")),($EVC,0x0000000000000000000000000000000000000000,0,$(cast calldata 'enableController(address,address)' "$SUB" "$HUB")),($HUB,$SUB,0,$(cast calldata 'borrow(uint256,address)' "${BORROW_USDC}000000" "$BORROWER"))]"
key "$LIQUIDATOR_PK" $USDC "approve(address,uint256)" "$HUB" 2000000000

END=$(cast block-number --rpc-url $R)
echo "== record blocks $((START + 1))..$END"
python3 - "$R" "$((START + 1))" "$END" "$OUT/txs.jsonl" <<'EOF'
import json, sys, urllib.request
r, a, b, out = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
def rpc(m, p):
    q = urllib.request.Request(r, json.dumps({"jsonrpc": "2.0", "id": 1, "method": m, "params": p}).encode(), {"content-type": "application/json"})
    return json.load(urllib.request.urlopen(q))["result"]
n = 0
with open(out, "w") as f:
    for bn in range(a, b + 1):
        for t in rpc("eth_getBlockByNumber", [hex(bn), True])["transactions"]:
            g = int(rpc("eth_getTransactionReceipt", [t["hash"]])["gasUsed"], 16)
            f.write(json.dumps({"from": t["from"], "to": t["to"], "input": t["input"], "value": t["value"],
                                "gas": hex(g * 3 // 2 + 50000)}) + "\n"); n += 1
print(n, "txs")
EOF
cat >"$OUT/stack.env" <<EOF
RMOCK=$RMOCK
ORACLE=$ORACLE
ADAPTER=$ADAPTER
ROUTER=$ROUTER
HUB=$HUB
ESCROW=$ESCROW
SUB=$SUB
FORK_BLOCK=$FORK_BLOCK
EOF
cat "$OUT/stack.env"
echo "debt $(c "$HUB" 'debtOf(address)(uint256)' "$SUB")  liquidity $(cast call "$HUB" 'accountLiquidity(address,bool)(uint256,uint256)' "$SUB" true --rpc-url $R | tr '\n' ' ')"
