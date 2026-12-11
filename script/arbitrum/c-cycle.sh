#!/usr/bin/env bash
# POP-101/POP-98: one full user cycle on instance C (Reality only), i.e. what the lite UI's Positions page does.
#   supply USDC -> escrow rAAPL into sub-account 1 -> one EVC batch: enable collateral +
#   controller, borrow + P1 origination-fee leg -> repay(max) + disableController -> redeem escrows -> redeem hub.
# Negative checks (eth_call): borrow without the fee leg reverts FeeShort; borrow(max) reverts AllCash;
# skim reverts SkimDisabled.
# Stage S0 only (P2 on the escrows, P1 fee 50 bps). For any stage, with a guardian pause and a liquidation, use
# script/arbitrum/c-check.sh.
#   MODE=fork FORK_RPC=http://127.0.0.1:8550 C_JSON=/tmp/opencode/deploy-c-fork/instance-c.json script/arbitrum/c-cycle.sh
#   MODE=live script/arbitrum/c-cycle.sh   (human-only: on-chain writes; needs fresh prices, dev wallet funds)
# Env: SUPPLY (USDC 6dp, default 5000000), BORROW (default 500000; the dev wallet holds ~0.005 rAAPL)
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
MODE=${MODE:-fork} LOGS=${LOGS:-/tmp/opencode/c-cycle-$MODE}
source script/arbitrum/lib.sh
chain_init
load_instance C
SUPPLY=${SUPPLY:-5000000} BORROW=${BORROW:-500000}
[ "$(cast call $E_RAAPL 'hookConfig()(address,uint32)' --rpc-url $R | head -1 | tr A-F a-f)" = "$(tr A-F a-f <<<"$P2")" ] || { echo "C is not in stage S0: use c-check.sh"; exit 1; }
FEE=$(( (BORROW * 50 + 9999) / 10000 ))
bal() { c "$1" 'balanceOf(address)(uint256)' "$2"; }
echo "hub $HUB  rAAPL escrow $E_RAAPL  fee $FEE"

log "supply"
send C1 "approve USDC" $USDC 'approve(address,uint256)' $HUB $SUPPLY
send C2 "hub.deposit $SUPPLY" $HUB 'deposit(uint256,address)' $SUPPLY $W

log "collateral"
b=$(bal $RAAPL $W); [ "$b" != 0 ] || { echo "no rAAPL on W"; exit 1; }
send C5 "approve rAAPL" $RAAPL 'approve(address,uint256)' $E_RAAPL $b
send C6 "rAAPL escrow.deposit -> S1" $E_RAAPL 'deposit(uint256,address)' $b $S1
expect_revert N1 "skim on a Reality escrow" 'SkimDisabled()' $E_RAAPL 'skim(uint256,address)' 1 $W

log "borrow"
EN=("$(item $EVC $ZERO "$(cast calldata 'enableCollateral(address,address)' $S1 $E_RAAPL)")"
    "$(item $EVC $ZERO "$(cast calldata 'enableController(address,address)' $S1 $HUB)")")
B=$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' $BORROW $W)")
F=$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' $FEE $AGENT)")
expect_revert N2 "borrow without fee leg" 'FeeShort()' $EVC "$BATCH_SIG" "$(batch "${EN[@]}" "$B")"
expect_revert N3 "borrow(max)" 'AllCash()' $EVC "$BATCH_SIG" "$(batch "${EN[@]}" "$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' $MAXU $W)")")"
a0=$(bal $USDC $AGENT)
send C7 "EVC batch: enable collateral + controller, borrow $BORROW + fee $FEE" $EVC "$BATCH_SIG" "$(batch "${EN[@]}" "$B" "$F")"
echo "  debt S1 $(c $HUB 'debtOf(address)(uint256)' $S1)  agent +$(( $(bal $USDC $AGENT) - a0 ))"
cast call $HUB 'accountLiquidity(address,bool)(uint256,uint256)' $S1 false --rpc-url $R | tr '\n' ' '; echo "(collateral value, liability value; borrow LTV)"

log "repay + unwind"
send C8 "approve USDC for repay" $USDC 'approve(address,uint256)' $HUB $MAXU
send C9 "EVC batch: repay(max) + disableController" $EVC "$BATCH_SIG" \
  "$(batch "$(item $HUB $W "$(cast calldata 'repay(uint256,address)' $MAXU $S1)")" "$(item $HUB $S1 "$(cast calldata 'disableController()')")")"
send C10 "revoke USDC allowance" $USDC 'approve(address,uint256)' $HUB 0
items=()
for e in $E_RAAPL; do b=$(bal $e $S1); [ "$b" != 0 ] && items+=("$(item $e $S1 "$(cast calldata 'redeem(uint256,address,address)' $b $W $S1)")"); done
send C11 "EVC batch: redeem escrows -> W" $EVC "$BATCH_SIG" "$(batch "${items[@]}")"
send C12 "hub.redeem all" $HUB 'redeem(uint256,address,address)' "$(bal $HUB $W)" $W $W
echo "W: USDC $(bal $USDC $W)  rAAPL $(bal $RAAPL $W)  hub totalAssets $(c $HUB 'totalAssets()(uint256)')"
