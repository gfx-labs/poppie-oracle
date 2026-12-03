#!/usr/bin/env bash
# Read-only snapshot of an Arbitrum test instance: dev-wallet and sub-account
# balances, escrow shares, hub shares/debt, EVC controllers and collaterals.
#   script/arbitrum/state.sh A|B|C   (run from the poppieOracle root)
set -euo pipefail
MODE=live LOGS=${LOGS:-/tmp/poppie-state}
source script/arbitrum/lib.sh
R=${RPC:-$LIVE}
load_instance "$1"
fmt() { python3 -c "import sys; print(f'{int(sys.argv[1])/10**int(sys.argv[2]):.6f}')" "$1" "$2"; }
echo "instance $1  hub $HUB  oracle $ORACLE"
echo "ETH W: $(cast balance $W --rpc-url $R --ether)"
echo "USDC W: $(fmt $(c $USDC 'balanceOf(address)(uint256)' $W) 6)  AAPLx W: $(fmt $(c $TOKEN 'balanceOf(address)(uint256)' $W) 18)  wrapper W: $(fmt $(c $WRAP 'balanceOf(address)(uint256)' $W) 18)  rAAPL W: $(fmt $(c $RAAPL 'balanceOf(address)(uint256)' $W) 18)"
echo "hub: totalAssets $(fmt $(c $HUB 'totalAssets()(uint256)') 6) cash $(fmt $(c $HUB 'cash()(uint256)') 6) borrows $(fmt $(c $HUB 'totalBorrows()(uint256)') 6) supply $(fmt $(c $HUB 'totalSupply()(uint256)') 6)"
for e in $ESCROWS; do echo "escrow $e: totalAssets $(fmt $(c $e 'totalAssets()(uint256)') 18)"; done
for a in $W $S1 $S2 $S3; do
  line="acct $a: hubShares $(fmt $(c $HUB 'balanceOf(address)(uint256)' $a) 6) debt $(fmt $(c $HUB 'debtOf(address)(uint256)' $a) 6)"
  for e in $ESCROWS; do line+=" esc${e:0:6} $(fmt $(c $e 'balanceOf(address)(uint256)' $a) 18)"; done
  line+=" ctrl $(cast call $EVC 'getControllers(address)(address[])' $a --rpc-url $R) coll $(cast call $EVC 'getCollaterals(address)(address[])' $a --rpc-url $R)"
  echo "$line"
done
