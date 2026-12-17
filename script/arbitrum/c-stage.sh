#!/usr/bin/env bash
# POP-98: move test instance C between configuration stages (definitions: script/arbitrum/c-stage-lib.sh).
#   S0  P1 on the hub (fee 50 bps), P2 on every escrow                  (the configuration C was deployed with)
#   S1  P1 on the hub (fee 0), stock skim block on every escrow, no P2   (the launch configuration, D19 amended)
# Usage:
#   MODE=fork script/arbitrum/c-stage.sh S1            anvil fork; nothing is sent to Arbitrum
#   MODE=fork FORK_RPC=http://127.0.0.1:8550 C_JSON=... script/arbitrum/c-stage.sh S0   reuse a running fork
#   MODE=live CONFIRM=1 script/arbitrum/c-stage.sh S1  human-only: on-chain writes from the dev wallet
#   script/arbitrum/c-stage.sh S1 --check-only          read, then CheckConfig against the manifest with S1 applied
# Steps (idempotent; each skipped when already in place):
#   1. read every hook config and P1's hub config; classify the current stage
#   2. preflight: the dev wallet governs the hub and every escrow; P1 is configured and not paused
#   3. configure first: P1.setHub with the stage's fee; for S0, P2.setEscrow/setSkimDisabled where missing
#   4. then hook: one atomic EVC batch of setHookConfig on every escrow not yet at the target (~2.7M gas for 89)
#   5. write the manifest with the stage applied (stages.<id> copied into hubs[0]) to deployments/fork/c-stage.json, run CheckConfig on it
#      (fails on any DIFF: the whole instance, not only the stage), then record it (live: deployments/arbitrum-c.json; fork: deployments/fork/arbitrum-c.json)
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
STAGE=${1:?usage: c-stage.sh S0|S1 [--check-only]}; CHECK_ONLY=${2:-}
MODE=${MODE:-fork} LOGS=${LOGS:-/tmp/opencode/c-stage-$MODE}
source script/arbitrum/lib.sh
source script/arbitrum/c-stage-lib.sh
chain_init
load_instance C
stage_params "$STAGE"

log "1. current state"
stage_read
CAND=deployments/fork/c-stage.json # candidate manifest (CheckConfig reads only ./deployments)
if [ "$MODE" = live ]; then SRC=$MANIFEST_C; else SRC=${C_JSON:-$MANIFEST_C}; fi
mkdir -p "$(dirname "$CAND")"
stage_manifest() { # the manifest with the stage applied, to $CAND
  python3 - "$STAGE" "$SRC" "$CAND" "$(cast block-number --rpc-url $R)" <<'EOF'
import datetime, json, sys
stage, src, out, block = sys.argv[1:5]
def apply(m):
    st, h = m["stages"][stage], m["hubs"][0]
    p, t, rcv = h["p1"], st["escrowHook"]["target"], st["originationFeeReceiver"]
    m["stage"] = dict(id=stage, at=datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%MZ"), block=int(block),
        hub=f"P1 HubGuard, ops {st['hubHookOps']}; fee {st['p1FeeBps']} bps" + (f" to {rcv}" if rcv else "")
            + f", {p['limitUsdc6'] / 1e6:g} USDC per {p['windowSec']}s, flash " + ("on" if p["flash"] else "off"),
        escrows=f"P2 EscrowGuard, ops {st['escrowHook']['ops']} (skim disabled via P2)" if t
            else f"stock skim block: hook config (address(0), ops {st['escrowHook']['ops']}); P2 storage left in place")
    m["deployment"]["design"] = {
        "S0": "v2, Reality only (POP-98), stage S0: audited oracle + adapter, stock Euler, P1 HubGuard on the hub, P2 EscrowGuard on every escrow; no P3-P5",
        "S1": "v2, Reality only (POP-98), stage S1 = launch configuration (D19 amended 2026-12-10): audited oracle + adapter, stock Euler, P1 HubGuard on the hub (fee 0), stock (address(0), OP_SKIM) on every escrow; P2 detached; no P3-P5",
    }[stage]
    h["hookOps"], h["escrowHook"] = st["hubHookOps"], dict(st["escrowHook"])
    h["p1"]["feeBps"] = st["p1FeeBps"]
    h["p1"]["feeReceiver"] = m["roles"]["originationFeeReceiver"] = rcv
    m["p2"]["installed"] = stage == "S0"
    return m
open(out, "w").write(json.dumps(apply(json.load(open(src))), indent=2) + "\n")
EOF
}
if [ -n "$CHECK_ONLY" ]; then stage_manifest; check_config "$CAND"; exit; fi

log "2. preflight"
[ "$(lc "$(c $HUB 'governorAdmin()(address)')")" = "$(lc $W)" ] || { echo "dev wallet is not the hub governor"; exit 1; }
for e in $ESCROWS; do
  [ "$(lc "$(c $e 'governorAdmin()(address)')")" = "$(lc $W)" ] || { echo "dev wallet is not the governor of escrow $e"; exit 1; }
done
read -r -a CFG <<<"$(p1_cfg_line)"
[ "${CFG[0]}" = true ] || { echo "P1 hub not configured"; exit 1; }
[ "${CFG[4]}" -le "$(now)" ] || { echo "P1 hub paused until ${CFG[4]}: unpause first"; exit 1; }
if [ "$MODE" = live ]; then
  [ "${CONFIRM:-}" = 1 ] || { echo "live mode writes to Arbitrum One: rerun with CONFIRM=1"; exit 1; }
  echo "  dev wallet ETH $(cast balance -e $W --rpc-url $R)"
else
  cast rpc anvil_setBalance $W 0xDE0B6B3A7640000 --rpc-url $R >/dev/null
fi
echo "  ok: dev wallet governs the hub and all $(wc -w <<<"$ESCROWS") escrows; P1 configured, not paused"

log "3. configure"
if [ "${CFG[1]}" = "$P1_FLASH" ] && [ "${CFG[2]}" = "$P1_FEE" ] && [ "${CFG[3]}" = "$P1_WINDOW" ] && [ "${CFG[6]}" = "$P1_LIMIT" ] \
   && [ "$(lc ${CFG[7]})" = "$(lc $P1_FEE_RCV)" ]; then
  echo "  skip: P1 hub config already fee $P1_FEE, limit $P1_LIMIT per ${P1_WINDOW}s, flash $P1_FLASH"
else
  send K1 "P1.setHub(hub, $P1_LIMIT, $P1_WINDOW, fee $P1_FEE, $P1_FEE_RCV, flash $P1_FLASH)" \
    $P1 'setHub(address,uint128,uint32,uint16,address,uint8)' $HUB $P1_LIMIT $P1_WINDOW $P1_FEE $P1_FEE_RCV $P1_FLASH
fi
if [ "$STAGE" = S0 ]; then # P2 must hold each escrow's group and skim flag before it is hooked
  eval "$(python3 - <<'EOF'
import json, os
f = os.environ.get("C_JSON")
m = json.load(open(f or "deployments/arbitrum-c.json"))
g = {"reality": m["p2"]["groups"]["reality"], "backed": m["p2"]["groups"]["backed (retired)"]}
print("ESC_GROUPS='" + " ".join(f"{x['escrow']}:{g[x['issuer']]}" for x in m["hubs"][0]["collateral"]) + "'")
EOF
)"
  for eg in $ESC_GROUPS; do
    e=${eg%%:*} g=${eg##*:}
    [ "$(lc "$(c $P2 'groupOf(address)(address)' $e)")" = "$(lc $g)" ] || send K2 "P2.setEscrow($e, $g)" $P2 'setEscrow(address,address)' $e $g
    [ "$(c $P2 'skimDisabled(address)(bool)' $e)" = true ] || send K2 "P2.setSkimDisabled($e)" $P2 'setSkimDisabled(address,bool)' $e true
  done
  echo "  P2 holds every escrow's group and skim flag"
fi

log "4. hook"
if [ "$HUB_HOOK" != "$(lc $P1)" ] || [ "$HUB_HOOK_OPS" != "$HUB_OPS" ]; then
  send K3 "hub.setHookConfig(P1, $HUB_OPS)" $HUB 'setHookConfig(address,uint32)' $P1 $HUB_OPS
fi
want="$(lc $ESC_TARGET):$ESC_OPS"; items=()
while IFS= read -r line; do
  [ -n "$line" ] || continue
  e=${line%%:*}; [ "${line#*:}" = "$want" ] && continue
  items+=("$(item $e $W "$(cast calldata 'setHookConfig(address,uint32)' $ESC_TARGET $ESC_OPS)")")
done <<<"$ESC_STATE"
if [ ${#items[@]} = 0 ]; then echo "  skip: every escrow already on $ESC_TARGET/$ESC_OPS"
else
  # EVC batches run their status checks last, so plain estimates under-provision them; unused gas is refunded
  if [ "$MODE" = fork ]; then SIGN=(--unlocked --from $W --gas-limit 8000000); else SIGN+=(--gas-limit 5000000); fi
  send K4 "EVC batch: setHookConfig($ESC_TARGET, $ESC_OPS) on ${#items[@]} escrows" $EVC "$BATCH_SIG" "$(batch "${items[@]}")"
fi

log "5. verify and record"
stage_manifest
check_config "$CAND"
if [ "$MODE" = live ]; then OUT=$MANIFEST_C; else OUT=$FORK_JSON; fi
cp "$CAND" "$OUT"; echo "  recorded stage $STAGE in $OUT"
