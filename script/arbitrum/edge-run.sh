#!/usr/bin/env bash
# Edge-case scenarios on both test instances: A (zero-contract) then B (peripheral).
#   MODE=fork (default) | live ; AAPL_PRICE (USD, required)
#   RUN="A B" (default): moves the collateral into each instance, runs its scenarios, ends with it back in B.
#   FORK_ONLY=1 (MODE=fork): issuer-key scenarios (multiplier halving, issuer pause, bad debt, flash loan),
#     each on an evm snapshot that is reverted afterwards.
# Every scenario restores the instance: no debt, prices at market, collateral back in place.
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
MODE=${MODE:-fork}; RUN=${RUN:-A B}
: "${AAPL_PRICE:?AAPL_PRICE required}"
LOGS=${LOGS:-/tmp/opencode/edge-$MODE}; mkdir -p "$LOGS"
. script/arbitrum/lib.sh
chain_init
[ "$MODE" = fork ] && : >"$LOGS/results.tsv"

P18=$(python3 -c "from decimal import Decimal; print(int(Decimal('$AAPL_PRICE')*10**18))")
MA=$(c $WRAP 'convertToAssets(uint256)(uint256)' 1000000000000000000); MR=$(c $RAAPL 'uiMultiplier()(uint256)')
PA=$(python3 -c "print($P18*$MA//10**18)"); PR=$(python3 -c "print($P18*$MR//10**18)")
pct() { python3 -c "print($1*$2//10000)"; }
fee() { python3 -c "print(($1*50+9999)//10000)"; }
isB() { [ "$INSTANCE" = B ]; }

# ---------------------------------------------------------------- instance-aware actions
push() { # "[assets]" "[prices]" desc
  if isB; then send "$SC" "$3 (P4.push)" $P4 'push(address[],uint128[])' "$1" "$2"
  else send "$SC" "$3 (keeper push)" $ORACLE 'keeperPushPrices(address[],uint128[])' "$1" "$2"; fi
}
push_reverts() { # asset price err desc
  if isB; then expect_revert "$SC" "$4" "$3" $P4 'push(address[],uint128[])' "[$1]" "[$2]"
  else expect_revert "$SC" "$4" "$3" $ORACLE 'keeperPushPrices(address[],uint128[])' "[$1]" "[$2]"; fi
}
fresh() { push "[$WRAP,$RAAPL]" "[$PA,$PR]" "prices to market"; }
admin_price() { # asset price desc : A instant; B submit (instant or queued) then second-admin approval
  local d; d=$(cast calldata 'adminSetPrice(address,uint128)' $1 $2)
  if ! isB; then send "$SC" "$3 (admin, instant)" $ORACLE 'adminSetPrice(address,uint128)' $1 $2; return; fi
  send "$SC" "$3 (P3.submit)" $P3 'submit(address,bytes)' $ORACLE $d
  local id; id=$(cast call $P3 'idOf(address,bytes)(bytes32)' $ORACLE $d --rpc-url $R)
  if [ "$(c $P3 'eta(bytes32)(uint256)' $id)" != 0 ]; then
    note "$SC" "$3: out of P3 band" "queued"
    send "$SC" "$3 (P3.approveQueued by second admin)" $P3 'approveQueued(address,bytes)' $ORACLE $d
  fi
}
oracle_admin() { # calldata desc : A direct; B via P3.submit (instant if it tightens)
  if isB; then send "$SC" "$2 (P3.submit)" $P3 'submit(address,bytes)' $ORACLE $1
  else send "$SC" "$2 (admin)" $ORACLE "$1"; fi
}
borrow_items() { # sub escrow amount -> enable + borrow (+ P1 fee leg on B)
  local s=$1 e=$2 a=$3
  local it="$(item $EVC $ZERO "$(cast calldata 'enableCollateral(address,address)' $s $e)"),$(item $EVC $ZERO "$(cast calldata 'enableController(address,address)' $s $HUB)"),$(item $HUB $s "$(cast calldata 'borrow(uint256,address)' $a $W)")"
  isB && it="$it,$(item $HUB $s "$(cast calldata 'borrow(uint256,address)' $(fee $a) $AGENT)")"
  echo "[$it]"
}
open_loan() { send "$SC" "sub $(echo $1 | cut -c39-42): borrow $3 against $(c $2 'asset()(address)' | cut -c1-6)…" $EVC "$BATCH_SIG" "$(borrow_items $1 $2 $3)"; }
close_loan() { # sub : repay all from W, disable controller
  local s=$1 d; d=$(c $HUB 'debtOf(address)(uint256)' $s)
  if [ "$d" = 0 ]; then
    cast call $EVC 'getControllers(address)(address[])' $s --rpc-url $R | grep -qi "${HUB:2}" && \
      send "$SC" "disable controller (no debt left)" $EVC "$BATCH_SIG" "$(batch "$(item $HUB $s "$(cast calldata 'disableController()')")")"
    return 0
  fi
  send "$SC" "approve hub" $USDC 'approve(address,uint256)' $HUB $((d+10000))
  send "$SC" "repay sub debt $d + disable controller" $EVC "$BATCH_SIG" "$(batch \
    "$(item $HUB $W "$(cast calldata 'repay(uint256,address)' $MAXU $s)")" "$(item $HUB $s "$(cast calldata 'disableController()')")")"
}
liquidate() { # sub escrow : W liquidates sub (EVC account 0 as liquidator)
  local s=$1 e=$2 mr
  wait_until $(( $(now) + 2 ))  # EVK liquidation cool-off (1 s)
  mr=$(cast call $HUB 'checkLiquidation(address,address,address)(uint256,uint256)' $W $s $e --rpc-url $R | head -1 | cut -d' ' -f1)
  [ "$mr" != 0 ] || { echo "not liquidatable"; exit 1; }
  note "$SC" "checkLiquidation maxRepay (USDC 6dp)" "$mr"
  send "$SC" "approve hub for liquidation repay" $USDC 'approve(address,uint256)' $HUB $((mr+10000))
  send "$SC" "EVC batch: liquidate sub (repay $mr), repay taken-over debt, disable controller" $EVC "$BATCH_SIG" "$(batch \
    "$(item $EVC $ZERO "$(cast calldata 'enableController(address,address)' $W $HUB)")" \
    "$(item $EVC $ZERO "$(cast calldata 'enableCollateral(address,address)' $W $e)")" \
    "$(item $HUB $W "$(cast calldata 'liquidate(address,address,uint256,uint256)' $s $e $mr 0)")" \
    "$(item $HUB $W "$(cast calldata 'repay(uint256,address)' $MAXU $W)")" \
    "$(item $HUB $W "$(cast calldata 'disableController()')")" \
    "$(item $EVC $ZERO "$(cast calldata 'disableCollateral(address,address)' $W $e)")")"
  note "$SC" "seized escrow shares held by liquidator" "$(c $e 'balanceOf(address)(uint256)' $W)"
}
return_seized() { # escrow sub
  [ "$(c $1 'balanceOf(address)(uint256)' $W)" = 0 ] && return 0
  send "$SC" "return seized escrow shares to the sub-account" $1 'transferFromMax(address,address)' $W $2
}

# ---------------------------------------------------------------- moving the collateral between instances
move_to() { # target instance; the other instance holds hub shares (W) and escrow shares (S1 AAPLx, S2 rAAPL)
  local to=$1 from; from=$([ "$to" = A ] && echo B || echo A)
  load_instance $to
  [ "$(c $E_RAAPL 'balanceOf(address)(uint256)' $S2)" != 0 ] && { echo "collateral already in $to"; return 0; }
  load_instance $from; SC=move
  log "withdraw collateral + loan from $from"
  local sh; sh=$(c $HUB 'balanceOf(address)(uint256)' $W)
  [ "$sh" != 0 ] && send move "$from hub: redeem $sh shares" $HUB 'redeem(uint256,address,address)' $sh $W $W
  for p in "$E_AAPL:$S1" "$E_RAAPL:$S2"; do local e=${p%%:*} s=${p#*:} n; n=$(c $e 'balanceOf(address)(uint256)' $s)
    [ "$n" != 0 ] && send move "$from escrow: redeem $n for sub" $EVC "$BATCH_SIG" "$(batch "$(item $e $s "$(cast calldata 'redeem(uint256,address,address)' $n $W $s)")")"
  done
  load_instance $to; SC=move
  log "deposit collateral + loan into $to"
  send move "approve $to hub 5 USDC" $USDC 'approve(address,uint256)' $HUB 5000000
  send move "$to hub: lend 5 USDC" $HUB 'deposit(uint256,address)' 5000000 $W
  local wa ra; wa=$(c $WRAP 'balanceOf(address)(uint256)' $W); ra=$(c $RAAPL 'balanceOf(address)(uint256)' $W)
  send move "approve AAPLx escrow" $WRAP 'approve(address,uint256)' $E_AAPL $wa
  send move "$to: escrow $wa AAPLx wrapper shares for sub1" $E_AAPL 'deposit(uint256,address)' $wa $S1
  send move "approve rAAPL escrow" $RAAPL 'approve(address,uint256)' $E_RAAPL $ra
  send move "$to: escrow $ra rAAPL for sub2" $E_RAAPL 'deposit(uint256,address)' $ra $S2
}

# ---------------------------------------------------------------- scenarios
s7_sanctions() { SC=S7; log "S7 sanctioned counterparty"; fresh
  local b; b="[$(item $EVC $ZERO "$(cast calldata 'enableCollateral(address,address)' $S2 $E_RAAPL)"),$(item $EVC $ZERO "$(cast calldata 'enableController(address,address)' $S2 $HUB)"),$(item $HUB $S2 "$(cast calldata 'borrow(uint256,address)' 100000 $RONIN)")"
  isB && b="$b,$(item $HUB $S2 "$(cast calldata 'borrow(uint256,address)' 500 $AGENT)")"
  probe S7 "borrow 0.10 to a Chainalysis-listed address" $EVC "$BATCH_SIG" "$b]"
  send S7 "approve hub 0.01 USDC" $USDC 'approve(address,uint256)' $HUB 10000
  if isB; then expect_revert S7 "lend 0.01 USDC with a Chainalysis-listed receiver" 'Blocked(address)' $HUB 'deposit(uint256,address)' 10000 $RONIN
  else expect_ok S7 "lend 0.01 USDC with a Chainalysis-listed receiver" $HUB 'deposit(uint256,address)' 10000 $RONIN; fi
  send S7 "revoke approval" $USDC 'approve(address,uint256)' $HUB 0
}
s6_fee_bypass() { SC=S6; log "S6 origination-fee bypass attempts"; fresh
  local en="$(item $EVC $ZERO "$(cast calldata 'enableCollateral(address,address)' $S2 $E_RAAPL)"),$(item $EVC $ZERO "$(cast calldata 'enableController(address,address)' $S2 $HUB)")"
  expect_revert S6 "borrow without a fee leg" 'FeeShort()' $EVC "$BATCH_SIG" "[$en,$(item $HUB $S2 "$(cast calldata 'borrow(uint256,address)' 500000 $W)")]"
  expect_revert S6 "borrow type(uint256).max (all cash)" 'AllCash()' $EVC "$BATCH_SIG" "[$en,$(item $HUB $S2 "$(cast calldata 'borrow(uint256,address)' $MAXU $W)")]"
  expect_ok S6 "borrow straight to the fee receiver owes no fee (funds land with the fee receiver)" $EVC "$BATCH_SIG" "[$en,$(item $HUB $S2 "$(cast calldata 'borrow(uint256,address)' 500000 $AGENT)")]"
  expect_ok S6 "fee paid by another account in the same batch (sub1 pays sub2's fee)" $EVC "$BATCH_SIG" "[$en,$(item $HUB $S2 "$(cast calldata 'borrow(uint256,address)' 500000 $W)"),$(item $EVC $ZERO "$(cast calldata 'enableCollateral(address,address)' $S1 $E_AAPL)"),$(item $EVC $ZERO "$(cast calldata 'enableController(address,address)' $S1 $HUB)"),$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' 2500 $AGENT)")]"
}
s13_debt_cap() { SC=S13; log "S13 P1 per-account debt cap"; fresh
  send S13 "P1.setDebtCap(hub, 1 USDC)" $P1 'setDebtCap(address,uint256)' $HUB 1000000
  expect_revert S13 "borrow 1.50 (+fee) past the cap" 'DebtCapExceeded(address)' $EVC "$BATCH_SIG" "$(borrow_items $S2 $E_RAAPL 1500000)"
  send S13 "P1.setDebtCap(hub, 0)" $P1 'setDebtCap(address,uint256)' $HUB 0
}
s4_keeper_pause_all() { SC=S4; log "S4 compromised keeper pauses every asset"; fresh
  if isB; then
    expect_revert S4 "keeper pauses both assets through P4 (budget 1/hour)" 'BudgetExceeded()' $P4 'pauseAssets(address[])' "[$WRAP,$RAAPL]"
    return
  fi
  send S4 "keeper pauseAssets([AAPLx, rAAPL])" $ORACLE 'pauseAssets(address[])' "[$WRAP,$RAAPL]"
  expect_revert S4 "AAPLx price read while paused" 'AssetIsPaused(address)' $ORACLE 'getPrice(address)(int256)' $WRAP
  expect_revert S4 "rAAPL price read while paused" 'AssetIsPaused(address)' $ORACLE 'getPrice(address)(int256)' $RAAPL
  note S4 "recovery" "admin must re-seed every paused asset, then the keeper unpauses it"
  admin_price $WRAP $PA "re-seed AAPLx"; admin_price $RAAPL $PR "re-seed rAAPL"
  fresh
}
s5_router_repoint() { SC=S5; log "S5 router repointed to a rogue price"; fresh
  if [ -z "${ROGUE:-}" ]; then
    local out; out=$(FOUNDRY_PROFILE=arb-lending forge create lib/euler-price-oracle/src/adapter/fixed/FixedRateOracle.sol:FixedRateOracle \
      --rpc-url "$R" "${FSIGN[@]/--sender/--from}" --broadcast --constructor-args $RAAPL $USD $(pct $PR 100000) 2>&1) || { echo "$out"; exit 1; }
    ROGUE=$(grep -oE 'Deployed to: 0x[0-9a-fA-F]{40}' <<<"$out" | grep -oE '0x[0-9a-fA-F]{40}')
    rec S5 "deploy rogue FixedRateOracle (rAAPL at 10x)" "$(grep -oE 'Transaction hash: 0x[0-9a-f]{64}' <<<"$out" | grep -oE '0x[0-9a-f]{64}')"
    echo "  rogue oracle $ROGUE"
  fi
  local d; d=$(cast calldata 'govSetConfig(address,address,address)' $RAAPL $USD $ROGUE)
  if isB; then
    expect_revert S5 "router.govSetConfig from the ops key" 'Governance_CallerNotGovernor()' $ROUTER 'govSetConfig(address,address,address)' $RAAPL $USD $ROGUE
    expect_revert S5 "P5.addRoute over an existing route" 'RouteExists(address)' $P5 'addRoute(address)' $RAAPL
    expect_ok S5 "P5.execute (timelock path; a delayed contract in production)" $P5 'execute(bytes)' $d
    return
  fi
  local q0; q0=$(c $ROUTER 'getQuote(uint256,address,address)(uint256)' 1000000000000000000 $E_RAAPL $USD)
  send S5 "router.govSetConfig(rAAPL -> rogue)" $ROUTER 'govSetConfig(address,address,address)' $RAAPL $USD $ROGUE
  note S5 "1 rAAPL escrow share in USD, before -> after" "$q0 -> $(c $ROUTER 'getQuote(uint256,address,address)(uint256)' 1000000000000000000 $E_RAAPL $USD)"
  send S5 "restore route to the adapter" $ROUTER 'govSetConfig(address,address,address)' $RAAPL $USD $ADAPTER
}
s3_admin_inflate() { SC=S3; log "S3 compromised oracle admin inflates rAAPL 10x"; fresh
  local p10; p10=$(pct $PR 100000)
  if isB; then
    local d; d=$(cast calldata 'adminSetPrice(address,uint128)' $RAAPL $p10)
    send S3 "P3.submit rAAPL x10" $P3 'submit(address,bytes)' $ORACLE $d
    [ "$(c $ORACLE 'getPrice(address)(int256)' $RAAPL)" = $PR ] && note S3 "rAAPL price after submit" "unchanged (queued 10 min)"
    expect_revert S3 "borrow 2.90 (+fee) against 5 USD of rAAPL" 'E_AccountLiquidity()' $EVC "$BATCH_SIG" "$(borrow_items $S2 $E_RAAPL 2900000)"
    send S3 "guardian cancels the queued x10" $P3 'cancel(bytes32)' "$(cast call $P3 'idOf(address,bytes)(bytes32)' $ORACLE $d --rpc-url $R)"
    return
  fi
  send S3 "adminSetPrice rAAPL x10 (instant)" $ORACLE 'adminSetPrice(address,uint128)' $RAAPL $p10
  local cash; cash=$(c $HUB 'cash()(uint256)')
  open_loan $S2 $E_RAAPL $((cash-100000))
  note S3 "hub cash left after the attacker borrow (USDC 6dp)" "$(c $HUB 'cash()(uint256)')"
  expect_revert S3 "lender withdraws 5 USDC" 'E_InsufficientCash()' $HUB 'redeem(uint256,address,address)' 5000000 $W $W
  close_loan $S2
  admin_price $RAAPL $PR "restore rAAPL price"
}
s1_liquidation() { SC=S1; log "S1 liquidation after a market drop (+ guards, gap reset)"; fresh
  open_loan $S2 $E_RAAPL 2400000
  isB && send S1 "P2.freeze sub2 (seizure must still pass)" $P2 'freeze(address[])' "[$S2]"
  push "[$RAAPL]" "[$(pct $PR 8500)]" "rAAPL -15%"
  push "[$RAAPL]" "[$(pct $PR 7650)]" "rAAPL -10% more"
  push_reverts $RAAPL $(pct $PR 6885) 'CumulativeDeviationExceeded(address,uint256,uint256)' "keeper walks rAAPL another -10% (31% from anchor)"
  push_reverts $RAAPL $(pct $PR 10000) 'CircuitBreakerTriggered(address,uint256,uint256)' "keeper pushes the +31% recovery in one step"
  liquidate $S2 $E_RAAPL
  if isB; then
    local t; t=$(now)
    send S1 "P2.addWindow(+30s, +150s)" $P2 'addWindow(address,uint40,uint40)' 0x0000000000000000000000000000000000000001 $((t+30)) $((t+150))
    wait_until $((t+35))
    local n; n=$(c $E_RAAPL 'balanceOf(address)(uint256)' $W)
    expect_revert S1 "liquidator redeems seized rAAPL inside an issuer window" 'InWindow()' $E_RAAPL 'redeem(uint256,address,address)' $n $W $W
    note S1 "liquidator exit" "blocked until the window ends; escrow-share transfers still allowed"
  else
    local n; n=$(c $E_RAAPL 'balanceOf(address)(uint256)' $W)
    expect_ok S1 "liquidator redeems seized rAAPL" $E_RAAPL 'redeem(uint256,address,address)' $n $W $W
  fi
  return_seized $E_RAAPL $S2
  close_loan $S2
  isB && send S1 "P2.unfreeze sub2" $P2 'unfreeze(address)' $S2
  admin_price $RAAPL $PR "gap reset: rAAPL back to market"
}
s3b_admin_crush() { SC=S3b; log "S3b compromised admin crushes rAAPL -40% to liquidate a healthy borrower"; fresh
  if isB; then open_loan $S2 $E_RAAPL 500000; else open_loan $S2 $E_RAAPL 2000000; fi
  local p; p=$(pct $PR 6000)  # -40%: healthy -> liquidatable, still solvent (no bad debt on our own hub)
  if isB; then
    local d; d=$(cast calldata 'adminSetPrice(address,uint128)' $RAAPL $p)
    send S3b "P3.submit rAAPL -40%" $P3 'submit(address,bytes)' $ORACLE $d
    wait_until $(( $(now) + 2 ))  # EVK liquidation cool-off
    note S3b "checkLiquidation maxRepay while queued" "$(cast call $HUB 'checkLiquidation(address,address,address)(uint256,uint256)' $W $S2 $E_RAAPL --rpc-url $R | head -1 | cut -d' ' -f1)"
    send S3b "guardian cancels the queued -40%" $P3 'cancel(bytes32)' "$(cast call $P3 'idOf(address,bytes)(bytes32)' $ORACLE $d --rpc-url $R)"
    return  # loan stays open for S2
  fi
  send S3b "adminSetPrice rAAPL -40% (instant)" $ORACLE 'adminSetPrice(address,uint128)' $RAAPL $p
  liquidate $S2 $E_RAAPL
  return_seized $E_RAAPL $S2
  close_loan $S2
  admin_price $RAAPL $PR "restore rAAPL price"
}
s2_stale() { SC=S2; log "S2 stale price"; fresh
  [ "$(c $HUB 'debtOf(address)(uint256)' $S2)" = 0 ] && open_loan $S2 $E_RAAPL 500000
  oracle_admin "$(cast calldata 'setAssetMaxPriceAge(address,uint40)' $RAAPL 60)" "rAAPL max price age 60 s (tighten)"
  push "[$RAAPL]" "[$PR]" "rAAPL fresh"
  wait_until $(( $(now) + 65 ))
  expect_revert S2 "borrow 0.10 more with a stale price" 'StalePrice()' $EVC "$BATCH_SIG" "$(borrow_items $S2 $E_RAAPL 100000)"
  expect_revert S2 "checkLiquidation with a stale price" 'StalePrice()' $HUB 'checkLiquidation(address,address,address)(uint256,uint256)' $W $S2 $E_RAAPL
  local dd; dd=$(c $HUB 'debtOf(address)(uint256)' $S2)
  send S2 "approve hub" $USDC 'approve(address,uint256)' $HUB $((dd+10000))
  probe S2 "partial repay (0.01) with a stale price" $HUB 'repay(uint256,address)' 10000 $S2
  expect_ok S2 "full repay with a stale price" $HUB 'repay(uint256,address)' $MAXU $S2
  close_loan $S2
  local d; d=$(cast calldata 'setAssetMaxPriceAge(address,uint40)' $RAAPL 0)
  if isB; then
    send S2 "P3.submit restore max price age (loosening: queued)" $P3 'submit(address,bytes)' $ORACLE $d
    local eta; eta=$(c $P3 'eta(bytes32)(uint256)' "$(cast call $P3 'idOf(address,bytes)(bytes32)' $ORACLE $d --rpc-url $R)")
    echo "  waiting for P3 delay until $eta"; wait_until $((eta+5))
    send S2 "P3.execute restore max price age" $P3 'execute(address,bytes)' $ORACLE $d
  else send S2 "restore max price age" $ORACLE "$d"; fi
  fresh
}
check_clean() { SC=end
  local d1 d2; d1=$(c $HUB 'debtOf(address)(uint256)' $S1); d2=$(c $HUB 'debtOf(address)(uint256)' $S2)
  [ "$d1" = 0 ] && [ "$d2" = 0 ] && [ "$(c $HUB 'totalBorrows()(uint256)')" = 0 ] || { echo "NOT CLEAN: debts $d1 $d2"; exit 1; }
  note end "instance clean" "no debt; sub1 $(c $E_AAPL 'balanceOf(address)(uint256)' $S1) AAPLx sh, sub2 $(c $E_RAAPL 'balanceOf(address)(uint256)' $S2) rAAPL; age $(cast call $ORACLE 'getAssetConfig(address)((bool,bool,uint16,uint16,uint40,uint40,uint128,uint128,uint40))' $RAAPL --rpc-url $R | grep -oE '[0-9]+\)$' | tr -d ')')"
}

# ---------------------------------------------------------------- fork-only (issuer keys)
s8_multiplier_halving() { SC=S8; log "S8 issuer halves the AAPLx multiplier (HONx-style error)"; fresh
  local t m upd; t=$(now); m=$(c $TOKEN 'getCurrentMultiplier()(uint256,uint256,uint256)'); upd=$(c $TOKEN 'multiplierUpdater()(address)')
  isB && send S8 "P2.addWindow around the activation" $P2 'addWindow(address,uint40,uint40)' 0x0000000000000000000000000000000000000001 $((t+30)) $((t+600))
  send_as $upd S8 "Backed updater: multiplier x0.5 at +60s" $TOKEN 'updateMultiplierValue(uint256,uint256,uint256)' $((m/2)) $m $((t+60))
  wait_until $((t+90))
  note S8 "wrapper convertToAssets(1e18) before -> after" "$MA -> $(c $WRAP 'convertToAssets(uint256)(uint256)' 1000000000000000000)"
  note S8 "oracle AAPLx price (unchanged)" "$(c $ORACLE 'getPrice(address)(int256)' $WRAP)"
  push_reverts $WRAP $((PA/2)) 'CircuitBreakerTriggered(address,uint256,uint256)' "keeper pushes the halved price (-50%)"
  send_as $BACKED_EOA S8 "fund W with 0.01 AAPLx token" $TOKEN 'transfer(address,uint256)' $W 10000000000000000
  local tb; tb=$(c $TOKEN 'balanceOf(address)(uint256)' $W)
  send S8 "approve wrapper" $TOKEN 'approve(address,uint256)' $WRAP $tb
  send S8 "wrap" $WRAP 'deposit(uint256,address)' $tb $W
  local ws; ws=$(c $WRAP 'balanceOf(address)(uint256)' $W)
  send S8 "approve escrow" $WRAP 'approve(address,uint256)' $E_AAPL $ws
  if isB; then expect_revert S8 "deposit freshly wrapped shares during the window" 'InWindow()' $E_AAPL 'deposit(uint256,address)' $ws $S3; return; fi
  send S8 "deposit freshly wrapped shares for sub3" $E_AAPL 'deposit(uint256,address)' $ws $S3
  local valOracle valTrue; valOracle=$(python3 -c "print($ws*$PA//10**18)"); valTrue=$((valOracle/2))
  note S8 "sub3 collateral at oracle price vs true value (USD 18dp)" "$valOracle vs $valTrue"
  local b; b=$(python3 -c "print($valTrue//10**12*95//100)")  # borrow ~95% of TRUE value: allowed at 50% LTV of the stale price
  open_loan $S3 $E_AAPL $b
  note S8 "sub3 borrowed vs true collateral value" "$b USDC 6dp vs $((valTrue/10**12)) (~95% LTV on real value)"
}
s9_issuer_pause() { SC=S9; log "S9 issuer pauses the AAPLx wrapper during a liquidation"; fresh
  open_loan $S1 $E_AAPL 2000000
  admin_price $WRAP $(pct $PA 3000) "AAPLx -70% (gap)"
  send_as $(c $WRAP 'pauser()(address)') S9 "Backed pauser: wrapper paused" $WRAP 'setPause(bool)' true
  liquidate $S1 $E_AAPL
  local n; n=$(c $E_AAPL 'balanceOf(address)(uint256)' $W)
  expect_any_revert S9 "liquidator redeems seized shares (wrapper paused)" $E_AAPL 'redeem(uint256,address,address)' $n $W $W
}
s11_bad_debt() { SC=S11; log "S11 gap beyond the liquidation bonus: bad debt"; fresh
  open_loan $S2 $E_RAAPL 2400000
  local ta; ta=$(c $HUB 'totalAssets()(uint256)')
  admin_price $RAAPL $(pct $PR 3000) "rAAPL -70% (gap)"
  liquidate $S2 $E_RAAPL
  note S11 "sub2 debt after liquidation" "$(c $HUB 'debtOf(address)(uint256)' $S2)"
  note S11 "hub totalAssets before -> after (lenders absorb the loss)" "$ta -> $(c $HUB 'totalAssets()(uint256)')"
}
s12_flash() { SC=S12; log "S12 flash loan"
  # deployed per run: fork-only scenarios revert their snapshot afterwards
  PROBE=$(FOUNDRY_PROFILE=arb-lending forge create script-lending/FlashProbe.sol:FlashProbe --rpc-url "$R" --unlocked --from $W --broadcast 2>&1 | grep -oE 'Deployed to: 0x[0-9a-fA-F]{40}' | grep -oE '0x[0-9a-fA-F]{40}')
  [ -n "$(cast code $PROBE --rpc-url $R | tr -d 0x)" ] || { echo "probe not deployed"; exit 1; }
  if isB; then expect_revert S12 "flash loan 1 USDC" 'FlashDisabled()' $PROBE 'go(address,uint256)' $HUB 1000000
  else send S12 "flash loan 1 USDC and return it" $PROBE 'go(address,uint256)' $HUB 1000000; fi
}

# ---------------------------------------------------------------- run
if [ "${FORK_ONLY:-0}" = 1 ]; then
  [ "$MODE" = fork ] || { echo "FORK_ONLY needs MODE=fork"; exit 1; }
  for inst in $RUN; do
    snap=$(cast rpc evm_snapshot --rpc-url $R | tr -d '"'); move_to $inst
    for s in ${FORK_SCENARIOS:-s8_multiplier_halving s9_issuer_pause s11_bad_debt s12_flash}; do
      [ "$inst" = B ] && [[ "$s" == s9_* || "$s" == s11_* ]] && continue
      inner=$(cast rpc evm_snapshot --rpc-url $R | tr -d '"'); $s; cast rpc evm_revert $inner --rpc-url $R >/dev/null
    done
    cast rpc evm_revert $snap --rpc-url $R >/dev/null
  done
  echo "results: $LOGS/results.tsv"; exit 0
fi
for inst in $RUN; do
  move_to $inst
  if [ "$inst" = A ]; then
    for s in ${SCENARIOS_A:-s7_sanctions s4_keeper_pause_all s5_router_repoint s3_admin_inflate s1_liquidation s3b_admin_crush s2_stale}; do $s; done
  else
    for s in ${SCENARIOS_B:-s7_sanctions s6_fee_bypass s13_debt_cap s4_keeper_pause_all s5_router_repoint s3_admin_inflate s1_liquidation s3b_admin_crush s2_stale}; do $s; done
  fi
  check_clean
done
echo "ROGUE=${ROGUE:-}" >"$LOGS/state.env"
echo "results: $LOGS/results.tsv"
