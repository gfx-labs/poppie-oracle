#!/usr/bin/env python3
"""Simulate a Safe transaction before signing it (POP-18 runbook step; POP-14 listing and recovery batches).

Runs the real Safe path, Safe.execTransaction -> MultiSendCallOnly (if more than one call) -> targets, against current
Arbitrum state on Tenderly. Signatures are not needed: the Safe's threshold is overridden to 1 and the first owner
sends with a pre-validated signature (v=1), so guards and modules still run. Nothing is broadcast.

Prints: pass/revert (with the revert data), gas, each inner call, emitted events, storage slots changed per contract,
and the Tenderly dashboard link. Exit code 0 on success, 1 on revert.

  script/arbitrum/tenderly-safe-presign.py --safe 0xSAFE --batch calls.json [--block N]
  calls.json: [{"to": "0x..", "data": "0x..", "value": "0"}, ...]  (Safe Transaction Builder JSON also accepted)
"""
import argparse, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import tenderly as T  # noqa: E402

E = dict(os.environ, FOUNDRY_DISABLE_NIGHTLY_WARNING="1")
MULTISEND_CALL_ONLY = "0x9641d764fc13c8B624c04430C7356C1C7C8102e2"  # Safe 1.4.1 canonical
ZERO = "0x0000000000000000000000000000000000000000"


def cast(*a):
    return subprocess.check_output(["cast", *map(str, a)], text=True, env=E).strip()


def load_calls(path):
    j = json.load(open(path))
    if isinstance(j, dict) and "transactions" in j:  # Safe Transaction Builder export
        j = [{"to": t["to"], "data": t.get("data") or "0x", "value": t.get("value") or "0"} for t in j["transactions"]]
    return [{"to": c["to"], "data": c.get("data") or "0x", "value": int(c.get("value") or 0)} for c in j]


def multisend_payload(calls):
    packed = b""
    for c in calls:
        data = bytes.fromhex(c["data"][2:])
        packed += bytes([0]) + bytes.fromhex(c["to"][2:].rjust(40, "0")) + c["value"].to_bytes(32, "big") \
            + len(data).to_bytes(32, "big") + data
    return cast("calldata", "multiSend(bytes)", "0x" + packed.hex())


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--safe", required=True)
    ap.add_argument("--batch", required=True)
    ap.add_argument("--block", type=int)
    ap.add_argument("--rpc", default=T.env("ARBITRUM_RPC_URL") or "https://arb-mainnet.g.alchemy.com/v2/" + T.env("ALCHEMY_API_KEY"))
    a = ap.parse_args()
    calls = load_calls(a.batch)
    owners = cast("call", a.safe, "getOwners()(address[])", "--rpc-url", a.rpc).strip("[]").split(", ")
    version = cast("call", a.safe, "VERSION()(string)", "--rpc-url", a.rpc).strip('"')
    owner = owners[0]
    if len(calls) == 1:
        to, value, data, op = calls[0]["to"], calls[0]["value"], calls[0]["data"], 0
    else:
        to, value, data, op = MULTISEND_CALL_ONLY, 0, multisend_payload(calls), 1
    exec_data = cast("calldata", "execTransaction(address,uint256,bytes,uint8,uint256,uint256,uint256,address,address,bytes)",
                     to, value, data, op, 0, 0, 0, ZERO, ZERO, T.safe_prevalidated_sig(owner))
    r = T.simulate(T.tx(owner, a.safe, exec_data, overrides=T.safe_threshold_override(a.safe, 1)), block=a.block, save=True)
    print(f"Safe {a.safe} (v{version}, {len(owners)} owners), {len(calls)} call(s) "
          f"{'via MultiSendCallOnly' if op == 1 else 'direct'}; simulated at block {r['block']} as owner {owner}")
    for i, c in enumerate(calls):
        print(f"  call {i}: to {c['to']} value {c['value']} selector {c['data'][:10]} ({(len(c['data']) - 2) // 2} bytes)")
    print(f"result: {'PASS' if r['ok'] else 'REVERT'}  gas {r['gas']}" + ("" if r["ok"] else f"  error {r['error']} data {r['output']}"))
    if not r["ok"] and "4753303133" in (r["output"] or ""):  # "GS013": the Safe wraps an inner call's failure
        steps = [T.tx(a.safe, c["to"], c["data"], value=c["value"]) for c in calls]
        inner = T.bundle(steps, block=a.block) if len(steps) > 1 else [T.simulate(steps[0], block=a.block)]
        for i, x in enumerate(inner):
            if not x["ok"]:
                try:
                    why = cast("4byte", x["output"][:10]) if x["output"] and len(x["output"]) >= 10 else ""
                except subprocess.CalledProcessError:
                    why = ""
                print(f"  GS013 = inner call {i} reverted: {x['output']} {why}")
                break
    names = [(l.get("name") or "?", (l.get("raw") or {}).get("address")) for l in r["logs"]]
    print("events:", ", ".join(f"{n}@{(addr or '')[:10]}" for n, addr in names) or "none")
    sd = (r["raw"]["transaction"].get("transaction_info") or {}).get("state_diff") or []
    per = {}
    for s in sd:
        per[s.get("address")] = per.get(s.get("address"), 0) + max(1, len(s.get("raw") or []))
    print("storage changed:", ", ".join(f"{k[:10]}:{v}" for k, v in per.items()) or "none")
    print(f"dashboard: https://dashboard.tenderly.co/{T.ACCOUNT}/{T.PROJECT}/simulator/{r['id']}")
    sys.exit(0 if r["ok"] else 1)


if __name__ == "__main__":
    main()
