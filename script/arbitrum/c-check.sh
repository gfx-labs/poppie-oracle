#!/usr/bin/env bash
# POP-98: the checklist every configuration stage of test instance C must pass (stages: c-stage-lib.sh).
# The stage is read from the chain (S0: P2 on the escrows, fee 50 bps; S1: stock skim block, fee 0).
#   K   hook configs and P1's hub config match the stage
#   U   user cycle: supply USDC, escrow rAAPL into sub-account 1, borrow (with the fee leg only if P1 charges one)
#   N   expected reverts: borrow(max) AllCash; skim SkimDisabled (S0) or E_OperationDisabled (S1);
#       S0: a borrow without the fee leg reverts FeeShort; S1: it succeeds
#   G   P1 guardian pause: borrow reverts Paused, repay passes; unpause
#   L   liquidation and seizure, in one atomic EVC batch: cut rAAPL's LTV to CUT_BORROW/CUT_LIQ (ramp 0), the dev wallet's
#       main account liquidates sub-account 1, takes over and repays the debt, restores the band's LTVs from the manifest
#       (rAAPL's collateral entry -> bands.<band>); return the seized shares
#   E   unwind: repay, disable the controller, redeem escrow and hub shares; end state clean
# Usage:
#   MODE=fork script/arbitrum/c-check.sh                     anvil fork (default)
#   MODE=fork FORK_RPC=http://127.0.0.1:8550 script/arbitrum/c-check.sh
#   MODE=live CONFIRM=1 script/arbitrum/c-check.sh           human-only: on-chain writes; needs fresh rAAPL price,
#                                                            dev wallet USDC and rAAPL, a little ETH
# Env: SUPPLY (USDC 6dp, default 2000000), BORROW (default 500000)
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
MODE=${MODE:-fork} LOGS=${LOGS:-/tmp/opencode/c-check-$MODE}
source script/arbitrum/lib.sh
source script/arbitrum/c-stage-lib.sh
chain_init
load_instance C
SUPPLY=${SUPPLY:-2000000} BORROW=${BORROW:-500000}
CUT_BORROW=2000 CUT_LIQ=2500 # test inputs: the LTV cut that makes sub-account 1 liquidatable
eval "$(python3 - <<'EOF'
import json, os
m = json.load(open(os.environ.get("C_JSON") or "deployments/arbitrum-c.json"))
c = next(x for x in m["hubs"][0]["collateral"] if x["symbol"] == "rAAPL")
print("LTV_BORROW={borrowLtv} LTV_LIQ={liqLtv}".format(**m["bands"][c["band"]]))
EOF
)"
if [ "$MODE" = live ]; then [ "${CONFIRM:-}" = 1 ] || { echo "live mode writes to Arbitrum One: rerun with CONFIRM=1"; exit 1; }
  SIGN+=(--gas-limit 3000000) # EVC batches: plain estimates under-provision the deferred checks; unused gas is refunded
else cast rpc anvil_setBalance $W 0xDE0B6B3A7640000 --rpc-url $R >/dev/null; fi
bal() { c "$1" 'balanceOf(address)(uint256)' "$2"; }
SC=K

log "K. stage"
stage_read
[ "$CUR_STAGE" != mixed ] || { echo "escrows are in a mixed state: run c-stage.sh first"; exit 1; }
STAGE=$CUR_STAGE
stage_assert "$STAGE" --cached
INSTANCE="C/$STAGE"
FEE=$(( P1_FEE == 0 ? 0 : (BORROW * P1_FEE + 9999) / 10000 ))
[ "$(c $HUB 'debtOf(address)(uint256)' $S1)" = 0 ] && [ "$(c $HUB 'debtOf(address)(uint256)' $W)" = 0 ] || { echo "sub-account 1 or the dev wallet already has debt: clean up first"; exit 1; }
echo "  checklist for $STAGE: borrow $BORROW, fee $FEE; rAAPL escrow $E_RAAPL"

log "U. supply + collateral"
SC=U
send U1 "approve USDC" $USDC 'approve(address,uint256)' $HUB $SUPPLY
send U2 "hub.deposit $SUPPLY" $HUB 'deposit(uint256,address)' $SUPPLY $W
b=$(bal $RAAPL $W); [ "$b" != 0 ] || { echo "no rAAPL on the dev wallet"; exit 1; }
send U3 "approve rAAPL" $RAAPL 'approve(address,uint256)' $E_RAAPL $b
send U4 "rAAPL escrow.deposit -> sub-account 1" $E_RAAPL 'deposit(uint256,address)' $b $S1

log "N. expected reverts"
if [ "$STAGE" = S0 ]; then expect_revert N1 "skim on a Reality escrow (P2)" 'SkimDisabled()' $E_RAAPL 'skim(uint256,address)' 1 $W
else expect_revert N1 "skim on a Reality escrow (stock skim block)" 'E_OperationDisabled()' $E_RAAPL 'skim(uint256,address)' 1 $W; fi
EN=("$(item $EVC $ZERO "$(cast calldata 'enableCollateral(address,address)' $S1 $E_RAAPL)")"
    "$(item $EVC $ZERO "$(cast calldata 'enableController(address,address)' $S1 $HUB)")")
B=$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' $BORROW $W)")
expect_revert N2 "borrow(max)" 'AllCash()' $EVC "$BATCH_SIG" "$(batch "${EN[@]}" "$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' $MAXU $W)")")"
if [ "$FEE" != 0 ]; then
  expect_revert N3 "borrow without the fee leg" 'FeeShort()' $EVC "$BATCH_SIG" "$(batch "${EN[@]}" "$B")"
  BORROW_ITEMS=("${EN[@]}" "$B" "$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' $FEE $AGENT)")")
else
  expect_ok N3 "borrow without a fee leg (fee 0)" $EVC "$BATCH_SIG" "$(batch "${EN[@]}" "$B")"
  BORROW_ITEMS=("${EN[@]}" "$B")
fi

log "U. borrow"
FEELBL=""; [ "$FEE" = 0 ] || FEELBL=" + fee $FEE"
send U5 "EVC batch: enable collateral + controller, borrow $BORROW$FEELBL" $EVC "$BATCH_SIG" "$(batch "${BORROW_ITEMS[@]}")"
note U5 "sub-account 1 debt" "$(c $HUB 'debtOf(address)(uint256)' $S1)"

log "G. P1 guardian pause"
SC=G
send G1 "approve hub for repays and the liquidation" $USDC 'approve(address,uint256)' $HUB $MAXU
send G2 "P1.pause(hub, 600s)" $P1 'pause(address,uint256)' $HUB 600
expect_revert G3 "borrow while paused" 'Paused()' $EVC "$BATCH_SIG" "$(batch "$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' 1000 $W)")")"
expect_ok G4 "repay 0.001 USDC while paused" $HUB 'repay(uint256,address)' 1000 $S1
send G5 "P1.unpause(hub)" $P1 'unpause(address)' $HUB

log "L. liquidation by LTV cut (atomic)"
SC=L
# One EVC batch from the dev wallet (hub governor and liquidator): cut rAAPL's LTV, liquidate sub-account 1, repay
# the debt taken over, release, restore the LTV. Atomic, because live third-party liquidators take the position
# within seconds of a standalone LTV cut (2026-12-11: 0x139a...e45a liquidated sub-account 1 between our two txs).
wait_until $(( $(now) + 2 )) # liquidation cool-off (1 s) since the borrow
LQ=("$(item $HUB $W "$(cast calldata 'setLTV(address,uint16,uint16,uint32)' $E_RAAPL $CUT_BORROW $CUT_LIQ 0)")"
    "$(item $EVC $ZERO "$(cast calldata 'enableController(address,address)' $W $HUB)")"
    "$(item $EVC $ZERO "$(cast calldata 'enableCollateral(address,address)' $W $E_RAAPL)")"
    "$(item $HUB $W "$(cast calldata 'liquidate(address,address,uint256,uint256)' $S1 $E_RAAPL $MAXU 1)")"
    "$(item $HUB $W "$(cast calldata 'repay(uint256,address)' $MAXU $W)")"
    "$(item $HUB $W "$(cast calldata 'disableController()')")"
    "$(item $EVC $ZERO "$(cast calldata 'disableCollateral(address,address)' $W $E_RAAPL)")"
    "$(item $HUB $W "$(cast calldata 'setLTV(address,uint16,uint16,uint32)' $E_RAAPL $LTV_BORROW $LTV_LIQ 0)")")
expect_revert L1 "liquidate without the LTV cut (account healthy)" 'E_MinYield()' $EVC "$BATCH_SIG" "$(batch "${LQ[@]:1:6}")"
expect_ok L2 "simulate: cut LTV, liquidate, repay, release, restore" $EVC "$BATCH_SIG" "$(batch "${LQ[@]}")"
d0=$(c $HUB 'debtOf(address)(uint256)' $S1)
send L3 "EVC batch: LTV $CUT_BORROW/$CUT_LIQ, liquidate sub-account 1 (repay max, min yield 1), repay taken-over debt, release, LTV $LTV_BORROW/$LTV_LIQ" $EVC "$BATCH_SIG" "$(batch "${LQ[@]}")"
seized=$(bal $E_RAAPL $W)
[ "$seized" != 0 ] || { echo "nothing seized"; exit 1; }
note L4 "debt repaid by the liquidation (USDC 6dp)" "$(( d0 - $(c $HUB 'debtOf(address)(uint256)' $S1) ))"
note L4 "seized rAAPL escrow shares held by the dev wallet" "$seized"
[ "$(c $HUB 'LTVBorrow(address)(uint16)' $E_RAAPL)" = $LTV_BORROW ] && [ "$(c $HUB 'LTVLiquidation(address)(uint16)' $E_RAAPL)" = $LTV_LIQ ] || { echo "rAAPL LTV not restored"; exit 1; }
send L6 "return seized shares to sub-account 1" $E_RAAPL 'transferFromMax(address,address)' $W $S1

log "E. unwind"
SC=E
d=$(c $HUB 'debtOf(address)(uint256)' $S1)
if [ "$d" != 0 ]; then
  send E1 "EVC batch: repay(max) + disableController" $EVC "$BATCH_SIG" \
    "$(batch "$(item $HUB $W "$(cast calldata 'repay(uint256,address)' $MAXU $S1)")" "$(item $HUB $S1 "$(cast calldata 'disableController()')")")"
else
  send E1 "disable controller (no debt left)" $EVC "$BATCH_SIG" "$(batch "$(item $HUB $S1 "$(cast calldata 'disableController()')")")"
fi
send E2 "revoke USDC allowance" $USDC 'approve(address,uint256)' $HUB 0
send E3 "redeem sub-account 1 escrow shares -> dev wallet" $EVC "$BATCH_SIG" \
  "$(batch "$(item $E_RAAPL $S1 "$(cast calldata 'redeem(uint256,address,address)' "$(bal $E_RAAPL $S1)" $W $S1)")")"
send E4 "hub.redeem all" $HUB 'redeem(uint256,address,address)' "$(bal $HUB $W)" $W $W
[ "$(c $HUB 'debtOf(address)(uint256)' $S1)" = 0 ] && [ "$(c $HUB 'debtOf(address)(uint256)' $W)" = 0 ] || { echo "NOT CLEAN: debt left"; exit 1; }
[ "$(c $HUB 'LTVBorrow(address)(uint16)' $E_RAAPL)" = $LTV_BORROW ] && [ "$(c $HUB 'LTVLiquidation(address)(uint16)' $E_RAAPL)" = $LTV_LIQ ] || { echo "NOT CLEAN: rAAPL LTV not restored"; exit 1; }
stage_assert "$STAGE" >/dev/null
note E5 "end state" "clean: no debt, LTV $LTV_BORROW/$LTV_LIQ, P1 not paused, stage $STAGE; dev wallet USDC $(bal $USDC $W) rAAPL $(bal $RAAPL $W)"
echo; echo "checklist passed for stage $STAGE ($LOGS/results.tsv)"
