# Instance C configuration stages (POP-98). Source after lib.sh, chain_init and load_instance C.
#   S0  P1 on the hub (ops 20579; fee 50 bps to the Oku agent, 10 USDC/h, flash off); P2 on every escrow (ops 63)
#   S1  the launch configuration (D19, amended 2026-12-10): P1 on the hub (ops 20579; fee 0, 10 USDC/h as a stand-in
#       for the POP-43 limit, flash off); every escrow on the stock skim block, hook config (address(0), OP_SKIM)
# P2's storage (groupOf, skimDisabled) is left in place in S1, so going back to S0 only re-hooks.
#   stage_params STAGE     sets P1_FEE P1_FEE_RCV P1_LIMIT P1_WINDOW P1_FLASH HUB_OPS ESC_TARGET ESC_OPS
#   stage_read             sets HUB_HOOK HUB_HOOK_OPS, ESC_STATE (escrow:target:ops per line), CUR_STAGE (S0|S1|mixed)
#   stage_assert STAGE [--cached]  exits 1 unless every hook config and P1's settings match STAGE
#                          (--cached: reuse the last stage_read)
#   p1_cfg_line            P1.cfg(hub) as "configured flash fee window pausedUntil windowStart limit receiver used"
HUB_OPS_P1=20579   # DEPOSIT|MINT|SKIM|BORROW|FLASHLOAN|VAULT_STATUS_CHECK (DeployV2Arb.HUB_OPS)
ESC_OPS_P2=63      # DEPOSIT|MINT|WITHDRAW|REDEEM|TRANSFER|SKIM (ListRealityArb.ESCROW_OPS)
OP_SKIM=32
P1_CFG_SIG='cfg(address)(bool,uint8,uint16,uint32,uint40,uint40,uint128,address,uint256)'

stage_params() {
  P1_LIMIT=10000000 P1_WINDOW=3600 P1_FLASH=0 HUB_OPS=$HUB_OPS_P1
  case "$1" in
    S0) P1_FEE=50 P1_FEE_RCV=$AGENT ESC_TARGET=$P2 ESC_OPS=$ESC_OPS_P2 ;;
    S1) P1_FEE=0 P1_FEE_RCV=$ZERO ESC_TARGET=$ZERO ESC_OPS=$OP_SKIM ;;
    *) echo "unknown stage $1 (S0|S1)"; exit 1 ;;
  esac
}

lc() { tr '[:upper:]' '[:lower:]' <<<"$1"; }
hookcfg() { cast call "$1" 'hookConfig()(address,uint32)' --rpc-url "$R" | tr '\n' ' ' | awk '{print tolower($1)":"$2}'; }

p1_cfg_line() { cast call $P1 "$P1_CFG_SIG" $HUB --rpc-url "$R" | awk '{print $1}' | tr '\n' ' '; }

stage_read() {
  local h; h=$(hookcfg $HUB); HUB_HOOK=${h%%:*} HUB_HOOK_OPS=${h##*:}
  ESC_STATE=""; local n0=0 n1=0 other=0 e s
  for e in $ESCROWS; do
    s=$(hookcfg $e); ESC_STATE+="$e:$s"$'\n'
    if [ "$s" = "$(lc $P2):$ESC_OPS_P2" ]; then n0=$((n0+1))
    elif [ "$s" = "$(lc $ZERO):$OP_SKIM" ]; then n1=$((n1+1))
    else other=$((other+1)); fi
  done
  local total; total=$(wc -w <<<"$ESCROWS")
  if [ "$n0" = "$total" ]; then CUR_STAGE=S0; elif [ "$n1" = "$total" ]; then CUR_STAGE=S1; else CUR_STAGE=mixed; fi
  echo "  hub hook $HUB_HOOK ops $HUB_HOOK_OPS; escrows: $n0 on P2/$ESC_OPS_P2, $n1 on stock skim block, $other other (of $total) -> $CUR_STAGE"
}

stage_assert() {
  stage_params "$1"; [ "${2:-}" = --cached ] || stage_read
  local bad=0
  [ "$HUB_HOOK" = "$(lc $P1)" ] && [ "$HUB_HOOK_OPS" = "$HUB_OPS" ] || { echo "  FAIL hub hook $HUB_HOOK/$HUB_HOOK_OPS, want P1/$HUB_OPS"; bad=1; }
  [ "$CUR_STAGE" = "$1" ] || { echo "  FAIL escrows are $CUR_STAGE, want $1"; bad=1; }
  local cfg; read -r -a cfg <<<"$(p1_cfg_line)"
  [ "${cfg[0]}" = true ] || { echo "  FAIL P1 hub not configured"; bad=1; }
  [ "${cfg[1]}" = "$P1_FLASH" ] && [ "${cfg[2]}" = "$P1_FEE" ] && [ "${cfg[3]}" = "$P1_WINDOW" ] && [ "${cfg[6]}" = "$P1_LIMIT" ] \
    && [ "$(lc ${cfg[7]})" = "$(lc $P1_FEE_RCV)" ] || { echo "  FAIL P1 cfg ${cfg[*]}, want flash $P1_FLASH fee $P1_FEE window $P1_WINDOW limit $P1_LIMIT receiver $P1_FEE_RCV"; bad=1; }
  [ "${cfg[4]}" -le "$(now)" ] || { echo "  FAIL P1 hub paused until ${cfg[4]}"; bad=1; }
  [ $bad = 0 ] || exit 1
  echo "  stage $1 verified: hub P1/$HUB_OPS (fee $P1_FEE bps, limit $P1_LIMIT per ${P1_WINDOW}s, flash $P1_FLASH); every escrow $ESC_TARGET/$ESC_OPS"
}
