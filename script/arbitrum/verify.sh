#!/usr/bin/env bash
# Verify every contract a deploy script created on Arbitrum One (Arbiscan, Etherscan v2 API).
#   script/arbitrum/verify.sh [broadcast/<Script>.s.sol/42161/run-latest.json ...]
# Default: the latest DeployOracleArb + DeployV2Arb broadcasts (instance C). Idempotent: contracts
# already verified (including bytecode-identical matches) are skipped. Factory-created contracts (Euler
# vault proxies, kink IRM) are verified by Arbiscan automatically and are not in the broadcast.
# Needs ARBISCAN_API_KEY in .env (an Etherscan v2 key works across chains).
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
export PATH="$HOME/.foundry/bin:$PATH" FOUNDRY_DISABLE_NIGHTLY_WARNING=1
ETHERSCAN_API_KEY="$(grep -E '^ARBISCAN_API_KEY=' .env | cut -d= -f2 | tr -d '\r"'"'"' ')"
export ETHERSCAN_API_KEY
RPC=${RPC:-https://arb1.arbitrum.io/rpc}
FILES=("$@")
[ ${#FILES[@]} -gt 0 ] || FILES=(broadcast/DeployOracleArb.s.sol/42161/run-latest.json broadcast/DeployV2Arb.s.sol/42161/run-latest.json)

# contract name -> "source path:name|foundry profile" (profile = the one the deploy script compiled under)
declare -A SRC=(
  [PoppieEulerOracle]="src/PoppieEulerOracle.sol:PoppieEulerOracle|default"
  [PoppieEulerAdapter]="src/PoppieEulerAdapter.sol:PoppieEulerAdapter|default"
  [FixedRateOracle]="lib/euler-price-oracle/src/adapter/fixed/FixedRateOracle.sol:FixedRateOracle|arb-lending"
  [EulerRouter]="lib/euler-price-oracle/src/EulerRouter.sol:EulerRouter|arb-lending"
  [HubGuard]="src/peripheral/capability/HubGuard.sol:HubGuard|arb-lending"
  [EscrowGuard]="src/peripheral/capability/EscrowGuard.sol:EscrowGuard|arb-lending"
)
fail=0
while read -r name addr; do
  spec=${SRC[$name]:-}
  if [ -z "$spec" ]; then echo "?? $name $addr: no source mapping (add it to verify.sh)"; fail=1; continue; fi
  out=$(FOUNDRY_PROFILE=${spec#*|} timeout 300 forge verify-contract "$addr" "${spec%|*}" --chain arbitrum --rpc-url "$RPC" \
    --guess-constructor-args --watch 2>&1) || true
  if grep -qE 'already verified|Pass - Verified' <<<"$out"; then echo "ok $name $addr"
  else echo "FAIL $name $addr: $(tail -3 <<<"$out" | tr '\n' ' ')"; fail=1; fi
done < <(python3 - "${FILES[@]}" <<'EOF'
import json, sys
for f in sys.argv[1:]:
    for t in json.load(open(f))["transactions"]:
        if t["transactionType"] in ("CREATE", "CREATE2"):
            print(t["contractName"], t["contractAddress"])
EOF
)
exit $fail
