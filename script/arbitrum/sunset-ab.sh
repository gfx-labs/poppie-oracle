#!/usr/bin/env bash
# POP-102: recover the dev wallet's funds from Arbitrum test instances A and B, then sunset both.
#   MODE=fork (default): anvil fork, dev wallet impersonated; nothing is sent to Arbitrum
#   MODE=live          : Arbitrum One, signer from signer.sh (GCP KMS / keystore) (human-only: on-chain writes)
# Run from the poppieOracle root. Idempotent: every step checks state first.
#
# Recovery (instance A holds everything; B is empty):
#   1. one EVC batch: sub-account 2 releases A's hub as controller (no debt), then both A escrows are
#      redeemed from sub-accounts 1 and 2 to the dev wallet (AAPLx stays wrapped, ready for instance C)
#   2. the dev wallet redeems its A hub shares (USDC)
# Sunset (A and B): supply and borrow caps 0 on every hub and escrow (raw cap 1 = 0 in EVK's AmountCap;
# raw 0 would mean "no cap"), and every oracle asset paused (A: oracle admin directly; B: P3 guardian).
# Withdrawals and repays stay open; deposits, borrows and pricing stop.
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
MODE=${MODE:-fork} LOGS=${LOGS:-/tmp/opencode/sunset-$MODE}
source script/arbitrum/lib.sh
chain_init
ZCAP=1

bal() { c "$1" 'balanceOf(address)(uint256)' "$2"; }

recover_a() {
  load_instance A; log "recover"
  local items=() b
  if cast call $EVC 'isControllerEnabled(address,address)(bool)' $S2 $HUB --rpc-url $R | grep -q true; then
    items+=("$(item $HUB $S2 "$(cast calldata 'disableController()')")")
  fi
  b=$(bal $E_RAAPL $S2); [ "$b" != 0 ] && items+=("$(item $E_RAAPL $S2 "$(cast calldata 'redeem(uint256,address,address)' $b $W $S2)")")
  b=$(bal $E_AAPL $S1); [ "$b" != 0 ] && items+=("$(item $E_AAPL $S1 "$(cast calldata 'redeem(uint256,address,address)' $b $W $S1)")")
  if [ ${#items[@]} -gt 0 ]; then send R1 "EVC batch: release controller, redeem escrows to W" $EVC "$BATCH_SIG" "$(batch "${items[@]}")"
  else echo "  skip: escrows already empty"; fi
  b=$(bal $HUB $W); if [ "$b" != 0 ]; then send R2 "redeem A hub shares ($b)" $HUB 'redeem(uint256,address,address)' $b $W $W
  else echo "  skip: hub shares already redeemed"; fi
}

sunset() {
  load_instance "$1"; log "sunset"
  local v
  for v in $HUB $ESCROWS; do
    if [ "$(cast call $v 'caps()(uint16,uint16)' --rpc-url $R | tr '\n' ' ')" != "$ZCAP $ZCAP " ]; then
      send S1 "caps 0 on $v" $v 'setCaps(uint16,uint16)' $ZCAP $ZCAP
    fi
  done
  local assets=$WRAP,$RAAPL paused
  paused=$(cast call $ORACLE 'getAssetConfig(address)((bool,bool,uint16,uint16,uint40,uint40,uint128,uint128,uint40))' $RAAPL --rpc-url $R | cut -d, -f2 | tr -d ' ')
  if [ "$paused" = true ]; then echo "  skip: oracle assets already paused"; return; fi
  if [ "$1" = A ]; then send S2 "pause oracle assets (admin)" $ORACLE 'pauseAssets(address[])' "[$assets]"
  else send S2 "pause oracle assets (P3 guardian)" $P3 'pauseAssets(address[])' "[$assets]"; fi
}

recover_a
sunset A
sunset B
log "after"; RPC=$R script/arbitrum/state.sh A | sed -n "2,3p;6,9p"
echo "W: USDC $(bal $USDC $W)  wrapper $(bal $WRAP $W)  rAAPL $(bal $RAAPL $W)"
