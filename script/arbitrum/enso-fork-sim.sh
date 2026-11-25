#!/usr/bin/env bash
# Simulates an Enso route on a LOCAL anvil fork of Arbitrum, impersonating the dev wallet.
# Nothing is signed with a real key and nothing is sent to Arbitrum.
#
#   script/arbitrum/enso-fork-sim.sh <tokenIn> <tokenOut> <amountIn> [wallet]
#
# Funds the impersonated wallet on the fork with tokenIn (from TOKEN_WHALE, default Aave's
# aUSDC pool on Arbitrum, which holds native USDC), approves the Enso router, sends the route tx,
# and prints the balance changes.
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
export PATH="$HOME/.foundry/bin:$PATH" FOUNDRY_DISABLE_NIGHTLY_WARNING=1
IN=$1 OUT=$2 AMT=$3
W=${4:-0x3CB68a6762041aA05E762814A8791CA9d98E79A0}
WHALE=${TOKEN_WHALE:-0x724dc807b04555b71ed48a6896b6F41593b8C637}
PORT=${ANVIL_PORT:-8546}
RPC=http://127.0.0.1:$PORT
ALCH=$(grep -E '^ALCHEMY_API_KEY=' .env | cut -d= -f2- | tr -d '\r"'"'"' ')
WORK=/tmp/opencode/enso-sim; mkdir -p "$WORK"

anvil --fork-url "https://arb-mainnet.g.alchemy.com/v2/$ALCH" --port "$PORT" --silent >"$WORK/anvil.log" 2>&1 &
APID=$!; trap 'kill $APID 2>/dev/null' EXIT
for _ in $(seq 1 60); do cast chain-id --rpc-url $RPC >/dev/null 2>&1 && break; sleep 1; done
echo "fork block $(cast block-number --rpc-url $RPC)"

# quote after the fork is up so an RFQ quote is as fresh as possible
script/arbitrum/enso-route.sh "$IN" "$OUT" "$AMT" "$W" >"$WORK/route.json"
read -r TO DATA VALUE < <(python3 -c 'import json; d=json.load(open("'"$WORK/route.json"'")); t=d["tx"]; print(t["to"], t["data"], t.get("value","0"))')
echo "route: $(python3 -c 'import json; d=json.load(open("'"$WORK/route.json"'")); print([r["protocol"] for r in d["route"]], "amountOut", d["amountOut"])')"

cast rpc anvil_setBalance $W 0xDE0B6B3A7640000 --rpc-url $RPC >/dev/null
cast rpc anvil_setBalance $WHALE 0xDE0B6B3A7640000 --rpc-url $RPC >/dev/null
cast rpc anvil_impersonateAccount $WHALE --rpc-url $RPC >/dev/null
cast send $IN 'transfer(address,uint256)' $W $AMT --from $WHALE --unlocked --rpc-url $RPC >/dev/null
cast rpc anvil_impersonateAccount $W --rpc-url $RPC >/dev/null
bal() { cast call $1 'balanceOf(address)(uint256)' $W --rpc-url $RPC | cut -d' ' -f1; }
echo "before: in=$(bal $IN) out=$(bal $OUT)"
cast send $IN 'approve(address,uint256)' $TO $AMT --from $W --unlocked --rpc-url $RPC >/dev/null
cast send $TO "$DATA" --value "$VALUE" --from $W --unlocked --gas-limit 3000000 --rpc-url $RPC --json >"$WORK/receipt.json" || true
python3 -c 'import json; r=json.load(open("'"$WORK/receipt.json"'")); print("status", r.get("status"), "gasUsed", int(r.get("gasUsed","0x0"),16))' 2>/dev/null || cat "$WORK/receipt.json"
echo "after:  in=$(bal $IN) out=$(bal $OUT)"
