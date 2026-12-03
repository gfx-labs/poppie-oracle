# Shared helpers for the Arbitrum test-instance runners. Source after setting MODE (fork|live) and LOGS.
#   chain_init            start anvil (fork) or select live; sets R, SIGN, FSIGN
#   load_instance A|B     instance addresses from deployments/arbitrum.json
#   send STEP DESC to sig args...            send a tx; record hash; stop on revert
#   expect_revert STEP DESC ERRSIG to sig... eth_call must revert with ERRSIG
#   expect_ok STEP DESC to sig args...       eth_call must succeed
#   send_as ADDR STEP DESC to sig args...    fork only: send as an impersonated account
# Results go to $LOGS/results.tsv: instance, step, action, result.
export PATH="$HOME/.foundry/bin:$PATH" FOUNDRY_DISABLE_NIGHTLY_WARNING=1
getv() { grep -E "^$1=" .env | head -1 | cut -d= -f2- | tr -d '\r"'"'"' '; }
LIVE="https://arb-mainnet.g.alchemy.com/v2/$(getv ALCHEMY_API_KEY)"

W=0x3CB68a6762041aA05E762814A8791CA9d98E79A0
S1=0x3CB68A6762041aa05E762814a8791ca9D98e79A1
S2=0x3Cb68A6762041aa05e762814A8791ca9d98e79a2
S3=0x3cB68A6762041Aa05E762814a8791CA9d98E79a3
AGENT=0x644950c41beb265ecbb3c093f83f7f5303e6f500
RONIN=0x098B716B8Aaf21512996dC57EB0615e2383E2f96
EVC=0x6302ef0F34100CDDFb5489fbcB6eE1AA95CD1066
USDC=0xaf88d065e77c8cC2239327C5EDb3A432268e5831
USD=0x0000000000000000000000000000000000000348
WRAP=0x943BF64D566c32A2Bcd41AC92FB63C111cC9De8f
TOKEN=0x9d275685dC284C8eB1C79f6ABA7a63Dc75ec890a
RAAPL=0xaBa5e0C80e9f58E391214689fB342049C0d31892
BACKED_EOA=0x5F7A4c11bde4f218f0025Ef444c369d838ffa2aD
ZERO=0x0000000000000000000000000000000000000000
BATCH_SIG='batch((address,address,uint256,bytes)[])'
MAXU=$(cast max-uint)

chain_init() {
  mkdir -p "$LOGS"; touch "$LOGS/results.tsv"
  if [ "$MODE" = fork ]; then
    if [ -n "${FORK_RPC:-}" ]; then R=$FORK_RPC; APID= # reuse a running anvil fork (scripts can be chained)
    else
      local port=${ANVIL_PORT:-8550}
      anvil --fork-url "$LIVE" --port $port --silent >"$LOGS/anvil.log" 2>&1 & APID=$!; trap 'kill $APID 2>/dev/null' EXIT
      for _ in $(seq 1 60); do cast chain-id --rpc-url http://127.0.0.1:$port >/dev/null 2>&1 && break; sleep 1; done
      R=http://127.0.0.1:$port
    fi
    cast rpc anvil_impersonateAccount $W --rpc-url $R >/dev/null
    SIGN=(--unlocked --from $W --gas-limit 5000000); FSIGN=(--unlocked --sender $W)
    export FOUNDRY_BROADCAST=$LOGS/broadcast FOUNDRY_CACHE_PATH=$LOGS/cache
  else
    R=$LIVE; local k; k="$(getv MAINNET_PRIVATE_KEY)"; SIGN=(--private-key "$k"); FSIGN=(--private-key "$k")
  fi
}

load_instance() {
  INSTANCE=$1
  eval "$(python3 - "$1" <<'EOF'
import json, os, sys
if sys.argv[1] == "C" and os.environ.get("C_JSON"):  # fork deployments: deploy-c.sh's instance-c.json
    i = json.load(open(os.environ["C_JSON"]))
else:
    i = json.load(open("deployments/arbitrum.json"))["instances"][{"A": "A-zeroContract", "B": "B-peripheral", "C": "C-v2"}[sys.argv[1]]]
e = i["escrows"]
out = dict(ORACLE=i["oracle"], ADAPTER=i["adapter"], ROUTER=i["router"], HUB=i["hub"],
           E_AAPL=e.get("aaplxWrapperV2") or e.get("AAPLx", ""), E_RAAPL=e.get("rAAPL", ""),
           ESCROWS="'" + " ".join(e.values()) + "'")
for n, f in (("P1", "P1_HubGuard"), ("P2", "P2_EscrowGuard"), ("P3", "P3_OracleAdminGuard"),
             ("P4", "P4_KeeperForwarder"), ("P5", "P5_RouterGovernor")):
    out[n] = i.get(f, "")
print(" ".join(f"{a}={b}" for a, b in out.items()))
EOF
)"
}

log() { printf '\n== [%s] %s\n' "${INSTANCE:-}" "$*"; }
rec() { printf '%s\t%s\t%s\t%s\n' "${INSTANCE:-}" "$1" "$2" "$3" >>"$LOGS/results.tsv"; }
c() { cast call "$@" --rpc-url "$R" | head -1 | cut -d' ' -f1; }
now() { cast block --rpc-url "$R" -f timestamp; }
wait_until() {
  local t=$1
  if [ "$MODE" = fork ]; then
    [ "$(now)" -lt "$t" ] && { cast rpc evm_setNextBlockTimestamp $t --rpc-url $R >/dev/null; cast rpc evm_mine --rpc-url $R >/dev/null; }
  else while [ "$(now)" -lt "$t" ]; do sleep 10; done; fi
  return 0
}
item() { printf '(%s,%s,0,%s)' "$1" "$2" "$3"; }
batch() { local IFS=,; echo "[$*]"; }
sel() { cast sig "$1" | cut -c3-; }

_send() { # STEP DESC SIGNARGS... -- to sig args
  local step=$1 desc=$2; shift 2
  local out; out=$(cast send "$@" --rpc-url "$R" --json 2>&1) || { echo "SEND FAILED [$step] $desc: ${out:0:600}"; exit 1; }
  local st h; read -r st h < <(python3 -c 'import json,sys; r=json.loads(sys.stdin.read()); print(r["status"], r["transactionHash"])' <<<"$out")
  [ "$st" = 0x1 ] || { echo "REVERTED [$step] $desc $h"; exit 1; }
  rec "$step" "$desc" "$h"; echo "  ok   $desc  $h"
}
send() { local step=$1 desc=$2; shift 2; _send "$step" "$desc" "$@" "${SIGN[@]}"; }
send_as() { # fork only
  local who=$1; shift
  [ "$MODE" = fork ] || { echo "send_as is fork-only"; exit 1; }
  cast rpc anvil_impersonateAccount $who --rpc-url $R >/dev/null
  cast rpc anvil_setBalance $who 0xDE0B6B3A7640000 --rpc-url $R >/dev/null
  local step=$1 desc=$2; shift 2
  _send "$step" "$desc" "$@" --unlocked --from $who --gas-limit 5000000
}
expect_revert() {
  local step=$1 desc=$2 err=$3; shift 3
  local out; out=$(cast call "$@" --from ${FROM:-$W} --rpc-url "$R" 2>&1) && { echo "EXPECTED REVERT $err, call succeeded [$step] $desc"; exit 1; }
  grep -qi "$(sel "$err")" <<<"$out" || { echo "WRONG REVERT [$step] $desc: wanted $err got: ${out:0:400}"; exit 1; }
  rec "$step" "$desc" "reverts ${err%%(*}"; echo "  blocked: $desc -> ${err%%(*}"
}
expect_any_revert() { # for reverts from third-party code (issuer tokens)
  local step=$1 desc=$2; shift 2
  local out; out=$(cast call "$@" --from ${FROM:-$W} --rpc-url "$R" 2>&1) && { echo "EXPECTED REVERT, call succeeded [$step] $desc"; exit 1; }
  rec "$step" "$desc" "reverts"; echo "  blocked: $desc -> ${out:0:120}"
}
expect_ok() {
  local step=$1 desc=$2; shift 2
  local out; out=$(cast call "$@" --from ${FROM:-$W} --rpc-url "$R" 2>&1) || { echo "EXPECTED SUCCESS [$step] $desc: ${out:0:400}"; exit 1; }
  rec "$step" "$desc" "succeeds"; echo "  allowed: $desc"
}
note() { rec "$1" "$2" "$3"; echo "  note: $2 = $3"; }
probe() { # record whatever happens
  local step=$1 desc=$2; shift 2
  local out
  if out=$(cast call "$@" --from ${FROM:-$W} --rpc-url "$R" 2>&1); then rec "$step" "$desc" "succeeds"; echo "  probe: $desc -> succeeds"
  else local s4; s4=$(grep -oE '0x[0-9a-f]{8}' <<<"$out" | head -1); local nm; nm=$(cast 4byte $s4 2>/dev/null | head -1)
    rec "$step" "$desc" "reverts ${nm:-$s4}"; echo "  probe: $desc -> reverts ${nm:-$s4}"; fi
}
