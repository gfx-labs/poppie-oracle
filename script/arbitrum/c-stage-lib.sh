# Instance C configuration stage S1, the launch configuration (POP-98; D19, amended 2026-12-10). Source after lib.sh, chain_init and load_instance C.
# The definition is in the manifest ($C_JSON, default deployments/arbitrum-c.json): stages.S1 (hub hook ops, P1 fee and
# fee receiver, escrow hook) and hubs[0].p1 (limit, window, flash). As committed: P1 on the hub (fee 0); every escrow on the
# stock skim block, hook config (address(0), OP_SKIM).
#   stage_params STAGE     sets P1_FEE P1_FEE_RCV P1_LIMIT P1_WINDOW P1_FLASH HUB_OPS ESC_TARGET ESC_OPS
#   stage_hook STAGE       prints the escrow hook of STAGE as "target:ops" (target lowercase, zero address for null)
#   stage_read             sets HUB_HOOK HUB_HOOK_OPS, ESC_STATE (escrow:target:ops per line), CUR_STAGE (S1|mixed)
#   stage_assert STAGE     fast pre-check, a few reads: hub hook, the rAAPL escrow hook, P1's hub config (the full diff is CheckConfig)
#   p1_cfg_line            P1.cfg(hub) as "configured flash fee window pausedUntil windowStart limit receiver used"
P1_CFG_SIG='cfg(address)(bool,uint8,uint16,uint32,uint40,uint40,uint128,address,uint256)'

# Manifest stage values as shell assignments; STAGE unknown is an error.
_stage_vars() {
  python3 - "$1" <<'EOF'
import json, os, sys
m = json.load(open(os.environ.get("C_JSON") or "deployments/arbitrum-c.json"))
z = "0x0000000000000000000000000000000000000000"
s, p = m["stages"].get(sys.argv[1]), m["hubs"][0]["p1"]
if s is None:
    sys.exit("unknown stage " + sys.argv[1] + " (" + "|".join(m["stages"]) + ")")
print(f"P1_FEE={s['p1FeeBps']} P1_FEE_RCV={s['originationFeeReceiver'] or z} P1_LIMIT={p['limitUsdc6']} P1_WINDOW={p['windowSec']} "
      f"P1_FLASH={p['flash']} HUB_OPS={s['hubHookOps']} ESC_TARGET={s['escrowHook']['target'] or z} ESC_OPS={s['escrowHook']['ops']}")
EOF
}

stage_params() { local v; v=$(_stage_vars "$1") || exit 1; eval "$v"; }
stage_hook() { local v; v=$(_stage_vars "$1") || exit 1; (eval "$v"; echo "$(lc $ESC_TARGET):$ESC_OPS"); }

lc() { tr '[:upper:]' '[:lower:]' <<<"$1"; }
hookcfg() { cast call "$1" 'hookConfig()(address,uint32)' --rpc-url "$R" | tr '\n' ' ' | awk '{print tolower($1)":"$2}'; }

p1_cfg_line() { cast call $P1 "$P1_CFG_SIG" $HUB --rpc-url "$R" | awk '{print $1}' | tr '\n' ' '; }

stage_read() {
  local h; h=$(hookcfg $HUB); HUB_HOOK=${h%%:*} HUB_HOOK_OPS=${h##*:}
  ESC_STATE=""; local n1=0 e s h1; h1=$(stage_hook S1)
  for e in $ESCROWS; do
    s=$(hookcfg $e); ESC_STATE+="$e:$s"$'\n'
    if [ "$s" = "$h1" ]; then n1=$((n1+1)); fi
  done
  local total; total=$(wc -w <<<"$ESCROWS")
  if [ "$n1" = "$total" ]; then CUR_STAGE=S1; else CUR_STAGE=mixed; fi
  echo "  hub hook $HUB_HOOK ops $HUB_HOOK_OPS; escrows: $n1 on S1 ($h1) of $total -> $CUR_STAGE"
}

stage_assert() {
  stage_params "$1"
  local bad=0 cfg
  [ "$(hookcfg $HUB)" = "$(lc $P1):$HUB_OPS" ] || { echo "  FAIL hub hook is not P1/$HUB_OPS"; bad=1; }
  [ "$(hookcfg $E_RAAPL)" = "$(stage_hook "$1")" ] || { echo "  FAIL rAAPL escrow hook is not $ESC_TARGET/$ESC_OPS"; bad=1; }
  read -r -a cfg <<<"$(p1_cfg_line)"
  [ "${cfg[0]}" = true ] || { echo "  FAIL P1 hub not configured"; bad=1; }
  [ "${cfg[1]}" = "$P1_FLASH" ] && [ "${cfg[2]}" = "$P1_FEE" ] && [ "${cfg[3]}" = "$P1_WINDOW" ] && [ "${cfg[6]}" = "$P1_LIMIT" ] \
    && [ "$(lc ${cfg[7]})" = "$(lc $P1_FEE_RCV)" ] || { echo "  FAIL P1 cfg ${cfg[*]}, want flash $P1_FLASH fee $P1_FEE window $P1_WINDOW limit $P1_LIMIT receiver $P1_FEE_RCV"; bad=1; }
  [ "${cfg[4]}" -le "$(now)" ] || { echo "  FAIL P1 hub paused until ${cfg[4]}"; bad=1; }
  [ $bad = 0 ] || exit 1
  echo "  stage $1 pre-check ok: hub P1/$HUB_OPS (fee $P1_FEE bps, limit $P1_LIMIT per ${P1_WINDOW}s, flash $P1_FLASH), rAAPL escrow $ESC_TARGET/$ESC_OPS, P1 not paused"
}
