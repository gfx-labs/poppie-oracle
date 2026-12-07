#!/usr/bin/env bash
# Instance B (peripheral design): fund from instance A, deploy, then demo every P1-P5 feature.
# HISTORICAL: instances A and B were retired 2026-12-03 (POP-102); instance C is live (POP-98).
#   MODE=fork (default): anvil fork of Arbitrum One, dev wallet impersonated, nothing sent to Arbitrum
#   MODE=live          : Arbitrum One, MAINNET_PRIVATE_KEY from .env
# Env: AAPL_PRICE (USD stock price, required); PHASES (default "fund deploy demo")
# Allowed actions are sent; blocked actions are eth_call simulations whose revert selector is checked.
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
export PATH="$HOME/.foundry/bin:$PATH" FOUNDRY_DISABLE_NIGHTLY_WARNING=1
: "${AAPL_PRICE:?AAPL_PRICE required}"
MODE=${MODE:-fork}; PHASES=${PHASES:-fund deploy demo}
getv() { grep -E "^$1=" .env | head -1 | cut -d= -f2- | tr -d '\r"'"'"' '; }
LIVE="https://arb-mainnet.g.alchemy.com/v2/$(getv ALCHEMY_API_KEY)"
LOGS=${LOGS:-/tmp/opencode/peripheral-$MODE}; mkdir -p "$LOGS"; TXS=$LOGS/txs.tsv; ADDR=$LOGS/addresses.env

W=0x3CB68a6762041aA05E762814A8791CA9d98E79A0
S1=0x3CB68A6762041aa05E762814a8791ca9D98e79A1; S2=0x3Cb68A6762041aa05e762814A8791ca9d98e79a2; S3=$(cast to-check-sum-address 0x3cb68a6762041aa05e762814a8791ca9d98e79a3)
AGENT=0x644950c41beb265ecbb3c093f83f7f5303e6f500   # P1 fee receiver (Oku agent wallet)
RONIN=0x098B716B8Aaf21512996dC57EB0615e2383E2f96   # on the Chainalysis list
EVC=0x6302ef0F34100CDDFb5489fbcB6eE1AA95CD1066; USDC=0xaf88d065e77c8cC2239327C5EDb3A432268e5831
WRAP=0x943BF64D566c32A2Bcd41AC92FB63C111cC9De8f; RAAPL=0xaBa5e0C80e9f58E391214689fB342049C0d31892
# instance A (zero-contract)
A_HUB=0xC008349b206f5457F8Ed9d0FAFAdF2A1A48e31fe; A_EAAPL=0x3b305f7fE4234f3B787a7c725F13FCB0D4806b4F; A_ERAAPL=0x20f2e3AbB5FDdc26B15D4EcED00D7182E2626d1b

if [ "$MODE" = fork ]; then
  anvil --fork-url "$LIVE" --port 8548 --silent >"$LOGS/anvil.log" 2>&1 & APID=$!; trap 'kill $APID' EXIT
  for _ in $(seq 1 60); do cast chain-id --rpc-url http://127.0.0.1:8548 >/dev/null 2>&1 && break; sleep 1; done
  R=http://127.0.0.1:8548; cast rpc anvil_impersonateAccount $W --rpc-url $R >/dev/null
  SIGN=(--unlocked --from $W --gas-limit 5000000); FSIGN=(--unlocked --sender $W)
  export FOUNDRY_BROADCAST=$LOGS/broadcast FOUNDRY_CACHE_PATH=$LOGS/cache
  : >"$TXS"
else
  R=$LIVE; K="$(getv MAINNET_PRIVATE_KEY)"; SIGN=(--private-key "$K"); FSIGN=(--private-key "$K")
  touch "$TXS"
fi

log() { printf '\n== %s\n' "$*"; }
send() { # step desc to sig args...
  local step=$1 desc=$2; shift 2
  local out; out=$(cast send "$@" "${SIGN[@]}" --rpc-url "$R" --json 2>&1) || { echo "SEND FAILED [$step] $desc: $out" | head -c 800; exit 1; }
  local st h; read -r st h < <(python3 -c 'import json,sys; r=json.loads(sys.stdin.read()); print(r["status"], r["transactionHash"])' <<<"$out")
  [ "$st" = 0x1 ] || { echo "REVERTED [$step] $desc $h"; exit 1; }
  printf '%s\t%s\t%s\n' "$step" "$desc" "$h" >>"$TXS"; echo "  ok  $desc  $h"
}
expect_revert() { # step desc errorSig to sig args...
  local step=$1 desc=$2 err=$3; shift 3
  local sel; sel=$(cast sig "$err")
  local out; out=$(cast call "$@" --from $W --rpc-url "$R" 2>&1) && { echo "EXPECTED REVERT $err but call succeeded [$step] $desc"; exit 1; }
  grep -qi "${sel#0x}" <<<"$out" || { echo "WRONG REVERT [$step] $desc: wanted $err ($sel) got: ${out:0:300}"; exit 1; }
  printf '%s\t%s\t%s\n' "$step" "$desc" "reverts $err (eth_call)" >>"$TXS"; echo "  blocked as expected: $desc -> $err"
}
expect_ok() { local step=$1 desc=$2; shift 2
  cast call "$@" --from $W --rpc-url "$R" >/dev/null 2>&1 || { echo "EXPECTED SUCCESS [$step] $desc"; cast call "$@" --from $W --rpc-url "$R" 2>&1 | head -3; exit 1; }
  printf '%s\t%s\t%s\n' "$step" "$desc" "succeeds (eth_call)" >>"$TXS"; echo "  allowed as expected: $desc"; }
c() { cast call "$@" --rpc-url "$R" | head -1 | cut -d' ' -f1; }
now() { cast block --rpc-url "$R" -f timestamp; }
wait_until() { # unix ts
  local t=$1
  if [ "$MODE" = fork ]; then cast rpc evm_setNextBlockTimestamp $t --rpc-url $R >/dev/null; cast rpc evm_mine --rpc-url $R >/dev/null
  else while [ "$(now)" -lt "$t" ]; do sleep 10; done; fi
}
item() { printf '(%s,%s,0,%s)' "$1" "$2" "$3"; }   # target onBehalfOf data
batch() { local IFS=,; echo "[$*]"; }
BATCH_SIG='batch((address,address,uint256,bytes)[])'

# ---------------------------------------------------------------- fund: unwind instance A collateral + loan
if [[ " $PHASES " == *" fund "* ]]; then
  log "fund: withdraw from instance A"
  sh=$(c $A_HUB 'balanceOf(address)(uint256)' $W)
  [ "$sh" != 0 ] && send fund "A hub: redeem $sh shares" $A_HUB 'redeem(uint256,address,address)' $sh $W $W
  for p in "$A_EAAPL:$S1" "$A_ERAAPL:$S2"; do e=${p%%:*}; s=${p#*:}; n=$(c $e 'balanceOf(address)(uint256)' $s)
    [ "$n" != 0 ] && send fund "A escrow $e: redeem $n for $s" $EVC "$BATCH_SIG" "$(batch "$(item $e $s "$(cast calldata 'redeem(uint256,address,address)' $n $W $s)")")"
  done
  echo "  W: USDC $(c $USDC 'balanceOf(address)(uint256)' $W) wrapper $(c $WRAP 'balanceOf(address)(uint256)' $W) rAAPL $(c $RAAPL 'balanceOf(address)(uint256)' $W)"
fi

# ---------------------------------------------------------------- deploy
if [[ " $PHASES " == *" deploy "* ]]; then
  log "deploy: oracle + adapter (audited bytecode, default profile)"
  VER=(); [ "$MODE" = live ] && VER=(--verify --etherscan-api-key "$(getv ARBISCAN_API_KEY)")
  KEEPER=$W forge script script/arbitrum/DeployOracleArb.s.sol --rpc-url "$R" "${FSIGN[@]}" --broadcast --slow "${VER[@]}" >"$LOGS/deploy-oracle.log" 2>&1 || { tail -30 "$LOGS/deploy-oracle.log"; exit 1; }
  ORACLE=$(grep -oE 'PoppieEulerOracle: +0x[0-9a-fA-F]{40}' "$LOGS/deploy-oracle.log" | grep -oE '0x[0-9a-fA-F]{40}')
  ADAPTER=$(grep -oE 'PoppieEulerAdapter: *0x[0-9a-fA-F]{40}' "$LOGS/deploy-oracle.log" | grep -oE '0x[0-9a-fA-F]{40}')
  echo "  oracle $ORACLE adapter $ADAPTER"
  log "deploy: lending stack + P1-P5 + install + listing"
  P18=$(python3 -c "from decimal import Decimal; print(int(Decimal('$AAPL_PRICE')*10**18))")
  FOUNDRY_PROFILE=arb-lending ORACLE=$ORACLE ADAPTER=$ADAPTER FEE_RECEIVER=$AGENT AAPL_PRICE18=$P18 \
    forge script script-lending/DeployPeripheralArb.s.sol --rpc-url "$R" "${FSIGN[@]}" --broadcast --slow "${VER[@]}" >"$LOGS/deploy-peripheral.log" 2>&1 || { tail -40 "$LOGS/deploy-peripheral.log"; exit 1; }
  g() { grep -E "^ +$1:" "$LOGS/deploy-peripheral.log" | head -1 | grep -oE '0x[0-9a-fA-F]{40}'; }
  cat >"$ADDR" <<EOF
ORACLE=$ORACLE
ADAPTER=$ADAPTER
USDC_USD=$(g 'USDC/USD FixedRateOracle')
ROUTER=$(g EulerRouter)
IRM=$(g 'Kink IRM')
HUB=$(g 'USDC hub')
E_AAPL=$(g 'AAPLx escrow')
E_RAAPL=$(g 'rAAPL escrow')
P1=$(g 'P1 HubGuard')
P2=$(g 'P2 EscrowGuard')
P3=$(g 'P3 OracleAdminGuard')
P4=$(g 'P4 KeeperForwarder')
P5=$(g 'P5 RouterGovernor')
EOF
  cat "$ADDR"
  . "$ADDR"
  # factory-created addresses were predicted in simulation: confirm them against the chain
  [ "$(c $HUB 'governorAdmin()(address)')" = $W ] && [ "$(cast call $HUB 'hookConfig()(address,uint32)' --rpc-url $R | head -1)" = $P1 ] \
    && [ "$(c $E_AAPL 'asset()(address)')" = $WRAP ] && [ "$(c $E_RAAPL 'asset()(address)')" = $RAAPL ] \
    && [ "$(c $ORACLE 'admin()(address)')" = $P3 ] && [ "$(c $ORACLE 'keeper()(address)')" = $P4 ] && [ "$(c $ROUTER 'governor()(address)')" = $P5 ] \
    || { echo "post-deploy check FAILED"; exit 1; }
  echo "  post-deploy check OK"
fi
. "$ADDR"

# ---------------------------------------------------------------- demo
[[ " $PHASES " == *" demo "* ]] || exit 0
MA=$(c $WRAP 'convertToAssets(uint256)(uint256)' 1000000000000000000); MR=$(c $RAAPL 'uiMultiplier()(uint256)')
read -r PA PR < <(python3 -c "from decimal import Decimal; p=int(Decimal('$AAPL_PRICE')*10**18); print(p*$MA//10**18, p*$MR//10**18)")
pct() { python3 -c "print($1*$2//10000)"; }
AG_USDC0=$(c $USDC 'balanceOf(address)(uint256)' $AGENT)
BORROW_FEE() { python3 -c "print(($1*50+9999)//10000)"; }

log "1. P4: keeper pushes through the forwarder"
send 1 "P4.push AAPLx $PA, rAAPL $PR" $P4 'push(address[],uint128[])' "[$WRAP,$RAAPL]" "[$PA,$PR]"

log "2. P1 origination fee"
send 2 "approve hub 5 USDC" $USDC 'approve(address,uint256)' $HUB 5000000
send 2 "lend 5 USDC into hub (P1 deposit hook)" $HUB 'deposit(uint256,address)' 5000000 $W
WS=$(c $WRAP 'balanceOf(address)(uint256)' $W)
send 2 "approve AAPLx escrow" $WRAP 'approve(address,uint256)' $E_AAPL $WS
send 2 "escrow $WS AAPLx wrapper shares for sub-account 1 (P2 deposit hook)" $E_AAPL 'deposit(uint256,address)' $WS $S1
EN1=$(item $EVC 0x0000000000000000000000000000000000000000 "$(cast calldata 'enableCollateral(address,address)' $S1 $E_AAPL)")
EN2=$(item $EVC 0x0000000000000000000000000000000000000000 "$(cast calldata 'enableController(address,address)' $S1 $HUB)")
B1=$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' 2000000 $W)")
F1=$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' $(BORROW_FEE 2000000) $AGENT)")
expect_revert 2 "borrow 2.00 USDC without the fee leg" 'FeeShort()' $EVC "$BATCH_SIG" "$(batch $EN1 $EN2 $B1)"
send 2 "EVC batch: enable, borrow 2.00 to W, borrow 0.01 fee to fee receiver" $EVC "$BATCH_SIG" "$(batch $EN1 $EN2 $B1 $F1)"
echo "  sub1 debt $(c $HUB 'debtOf(address)(uint256)' $S1) | fee receiver +$(( $(c $USDC 'balanceOf(address)(uint256)' $AGENT) - AG_USDC0 ))"

log "3. P1 borrow limit (3 USDC / hour, net)"
expect_revert 3 "borrow 1.50 more in the same hour" 'LimitExceeded()' $EVC "$BATCH_SIG" \
  "$(batch "$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' 1500000 $W)")" "$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' $(BORROW_FEE 1500000) $AGENT)")")"

log "4. P1 flash loans off"
expect_revert 4 "flashLoan" 'FlashDisabled()' $HUB 'flashLoan(uint256,bytes)' 1 0x

log "5. P1 sanctions + denylist"
expect_revert 5 "borrow to a Chainalysis-listed receiver" "Blocked(address)" $EVC "$BATCH_SIG" \
  "$(batch "$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' 100000 $RONIN)")" "$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' 500 $AGENT)")")"
send 5 "P1.deny sub-account 3" $P1 'deny(address[])' "[$S3]"
expect_revert 5 "deposit to denied sub-account 3" "Blocked(address)" $HUB 'deposit(uint256,address)' 1000 $S3
send 5 "P1.removeDenied sub-account 3" $P1 'removeDenied(address)' $S3

log "6. P1 guardian pause (borrows only)"
send 6 "approve hub 3 USDC for repays" $USDC 'approve(address,uint256)' $HUB 3000000
send 6 "P1.pause(hub, 600s)" $P1 'pause(address,uint256)' $HUB 600
expect_revert 6 "borrow while paused" 'Paused()' $EVC "$BATCH_SIG" \
  "$(batch "$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' 100000 $W)")" "$(item $HUB $S1 "$(cast calldata 'borrow(uint256,address)' 500 $AGENT)")")"
expect_ok 6 "repay 0.01 while paused" $HUB 'repay(uint256,address)' 10000 $S1
send 6 "P1.unpause(hub)" $P1 'unpause(address)' $HUB

log "7. P3 admin price paths (AAPLx wrapper; band 5%, delay 10 min)"
D=$(cast calldata 'adminSetPrice(address,uint128)' $WRAP $(pct $PA 10200)); send 7 "P3.submit +2% (in band: instant)" $P3 'submit(address,bytes)' $ORACLE $D
echo "  price now $(c $ORACLE 'getPrice(address)(int256)' $WRAP)"
DQ=$(cast calldata 'adminSetPrice(address,uint128)' $WRAP $(pct $PA 9400)); send 7 "P3.submit -6% (out of band: queued)" $P3 'submit(address,bytes)' $ORACLE $DQ
ETA=$(c $P3 'eta(bytes32)(uint256)' "$(cast call $P3 'idOf(address,bytes)(bytes32)' $ORACLE $DQ --rpc-url $R)")
DA=$(cast calldata 'adminSetPrice(address,uint128)' $WRAP $(pct $PA 9200)); send 7 "P3.submit -8% (queued)" $P3 'submit(address,bytes)' $ORACLE $DA
DC=$(cast calldata 'adminSetPrice(address,uint128)' $WRAP $(pct $PA 8800)); send 7 "P3.submit -12% (queued)" $P3 'submit(address,bytes)' $ORACLE $DC
echo "  price still $(c $ORACLE 'getPrice(address)(int256)' $WRAP) (queued moves not applied)"
expect_revert 7 "execute -6% before eta" 'TooEarly(bytes32)' $P3 'execute(address,bytes)' $ORACLE $DQ
send 7 "P3.approveQueued -8% (second admin: lands now)" $P3 'approveQueued(address,bytes)' $ORACLE $DA
echo "  price now $(c $ORACLE 'getPrice(address)(int256)' $WRAP)"
send 7 "P3.cancel -12% (guardian)" $P3 'cancel(bytes32)' "$(cast call $P3 'idOf(address,bytes)(bytes32)' $ORACLE $DC --rpc-url $R)"

log "8. P2 scheduled window (deposits and withdrawals frozen inside)"
T=$(now); WS0=$((T+60)); WE=$((T+60+480))
send 8 "P2.addWindow(group 1, +60s, +540s)" $P2 'addWindow(address,uint40,uint40)' 0x0000000000000000000000000000000000000001 $WS0 $WE
RB=$(c $RAAPL 'balanceOf(address)(uint256)' $W)
send 8 "approve rAAPL escrow" $RAAPL 'approve(address,uint256)' $E_RAAPL $RB
wait_until $((WS0+5))
expect_revert 8 "rAAPL deposit inside the window" 'InWindow()' $E_RAAPL 'deposit(uint256,address)' $RB $S2
expect_revert 8 "AAPLx escrow withdrawal inside the window" 'InWindow()' $EVC "$BATCH_SIG" \
  "$(batch "$(item $E_AAPL $S1 "$(cast calldata 'redeem(uint256,address,address)' 1000000000 $W $S1)")")"
wait_until $((WE+5))

log "9. P3 delayed execute"
wait_until $((ETA+5))
send 9 "P3.execute -6% after the delay" $P3 'execute(address,bytes)' $ORACLE $DQ
echo "  price now $(c $ORACLE 'getPrice(address)(int256)' $WRAP)"
send 9 "P4.push AAPLx back to market $PA" $P4 'push(address[],uint128[])' "[$WRAP]" "[$PA]"

log "10. P4 keeper pause budget (1 per hour) and P3 recovery"
send 10 "P4.pauseAssets rAAPL (keeper pause: price wiped)" $P4 'pauseAssets(address[])' "[$RAAPL]"
expect_revert 10 "second keeper pause in the window" 'BudgetExceeded()' $P4 'pauseAssets(address[])' "[$WRAP]"
DR=$(cast calldata 'adminSetPrice(address,uint128)' $RAAPL $PR)
send 10 "P3.submit rAAPL recovery price (no pre-pause record: queued)" $P3 'submit(address,bytes)' $ORACLE $DR
[ "$(c $P3 'eta(bytes32)(uint256)' "$(cast call $P3 'idOf(address,bytes)(bytes32)' $ORACLE $DR --rpc-url $R)")" != 0 ] || { echo "recovery was not queued"; exit 1; }
send 10 "P3.approveQueued rAAPL recovery" $P3 'approveQueued(address,bytes)' $ORACLE $DR
send 10 "P4.push rAAPL (unpauses)" $P4 'push(address[],uint128[])' "[$RAAPL]" "[$PR]"

log "11. rAAPL collateral after the window: escrow + fee-paying borrow"
send 11 "escrow $RB rAAPL for sub-account 2" $E_RAAPL 'deposit(uint256,address)' $RB $S2
AG1=$(c $USDC 'balanceOf(address)(uint256)' $AGENT)
send 11 "EVC batch: enable, borrow 0.50 to W, borrow 0.0025 fee" $EVC "$BATCH_SIG" "$(batch \
  "$(item $EVC 0x0000000000000000000000000000000000000000 "$(cast calldata 'enableCollateral(address,address)' $S2 $E_RAAPL)")" \
  "$(item $EVC 0x0000000000000000000000000000000000000000 "$(cast calldata 'enableController(address,address)' $S2 $HUB)")" \
  "$(item $HUB $S2 "$(cast calldata 'borrow(uint256,address)' 500000 $W)")" \
  "$(item $HUB $S2 "$(cast calldata 'borrow(uint256,address)' $(BORROW_FEE 500000) $AGENT)")")"
echo "  sub2 debt $(c $HUB 'debtOf(address)(uint256)' $S2) | fee receiver +$(( $(c $USDC 'balanceOf(address)(uint256)' $AGENT) - AG1 ))"

log "12. P2 freeze (court-order style)"
send 12 "P2.freeze sub-account 2" $P2 'freeze(address[])' "[$S2]"
expect_revert 12 "frozen account transfers escrow shares" 'Frozen(address)' $EVC "$BATCH_SIG" \
  "$(batch "$(item $E_RAAPL $S2 "$(cast calldata 'transfer(address,uint256)' $W 1000000000)")")"
send 12 "P2.unfreeze sub-account 2" $P2 'unfreeze(address)' $S2

log "13. P5 add-only router governance"
expect_revert 13 "addRoute for an existing route" 'RouteExists(address)' $P5 'addRoute(address)' $WRAP
expect_revert 13 "addResolvedVault for an existing entry" 'IsResolvedVault(address)' $P5 'addResolvedVault(address)' $E_AAPL
expect_revert 13 "addResolvedVault for a vault whose asset isn't routed to the adapter" 'AssetNotRouted(address,address)' $P5 'addResolvedVault(address)' $A_HUB
OUT=$(cast call $P5 'addRoute(address)' $USDC --from $AGENT --rpc-url $R 2>&1) || true
grep -qi "$(cast sig 'Unauthorized()' | cut -c3-)" <<<"$OUT" && { printf '13\tnon-ops caller\treverts Unauthorized() (eth_call)\n' >>"$TXS"; echo "  blocked as expected: non-ops caller -> Unauthorized()"; } || { echo "P5 non-ops check failed: $OUT"; exit 1; }

log "14. wind-down: repay both loans (repay is never hooked)"
send 14 "approve hub for repays" $USDC 'approve(address,uint256)' $HUB 3000000
send 14 "EVC batch: repay sub1 + sub2 in full, disable controllers" $EVC "$BATCH_SIG" "$(batch \
  "$(item $HUB $W "$(cast calldata 'repay(uint256,address)' $(cast max-uint) $S1)")" \
  "$(item $HUB $W "$(cast calldata 'repay(uint256,address)' $(cast max-uint) $S2)")" \
  "$(item $HUB $S1 "$(cast calldata 'disableController()')")" "$(item $HUB $S2 "$(cast calldata 'disableController()')")")"
send 14 "revoke hub allowance" $USDC 'approve(address,uint256)' $HUB 0
echo "  debts $(c $HUB 'debtOf(address)(uint256)' $S1) / $(c $HUB 'debtOf(address)(uint256)' $S2) | hub borrows $(c $HUB 'totalBorrows()(uint256)') | fee receiver total +$(( $(c $USDC 'balanceOf(address)(uint256)' $AGENT) - AG_USDC0 ))"
echo "  W: USDC $(c $USDC 'balanceOf(address)(uint256)' $W) ETH $(cast balance $W --ether --rpc-url $R)"
log "done: $TXS"
