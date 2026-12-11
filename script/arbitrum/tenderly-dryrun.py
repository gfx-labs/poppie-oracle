#!/usr/bin/env python3
"""Dry-run a sequence of EOA transactions on Tenderly before running them live (POP-98 stages and liquidations).

Runs the steps in order as one Tenderly bundle against current Arbitrum state (each step sees the previous one's state;
nothing broadcast). Use it as the "tenderly" mode of the C stage scripts: write the planned transactions to a file,
dry-run them, and only then run them live. For Safe-signed batches use tenderly-safe-presign.py instead.

  script/arbitrum/tenderly-dryrun.py steps.json [--block N] [--gap 2]
  steps.json: [{"note": "...", "from": "0x..", "to": "0x..", "data": "0x..", "value": "0"}, ...]
  --gap S: advance the block timestamp S seconds per step (time-based guards, e.g. EVK's liquidation cool-off)

Exit code 0 only if every step succeeds.
"""
import argparse, json, os, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import tenderly as T  # noqa: E402

E = dict(os.environ, FOUNDRY_DISABLE_NIGHTLY_WARNING="1")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("steps")
    ap.add_argument("--block", type=int)
    ap.add_argument("--gap", type=int, default=0)
    a = ap.parse_args()
    steps = json.load(open(a.steps))
    ts0 = None
    if a.gap:
        rpc = T.env("ARBITRUM_RPC_URL") or "https://arb-mainnet.g.alchemy.com/v2/" + T.env("ALCHEMY_API_KEY")
        blk = str(a.block) if a.block else "latest"
        ts0 = int(json.loads(subprocess.check_output(["cast", "block", blk, "--json", "--rpc-url", rpc], text=True,
                                                     env=E))["timestamp"], 16)
    txs = [T.tx(s["from"], s["to"], s.get("data") or "0x", value=int(s.get("value") or 0),
                timestamp=(ts0 + (i + 1) * a.gap) if ts0 else None) for i, s in enumerate(steps)]
    rs = T.bundle(txs, block=a.block, save=True)
    ok = True
    for s, r in zip(steps, rs):
        why = ""
        if not r["ok"] and r["output"] and len(r["output"]) >= 10:
            try:
                why = subprocess.check_output(["cast", "4byte", r["output"][:10]], text=True, env=E,
                                              stderr=subprocess.DEVNULL).strip().splitlines()[0]
            except subprocess.CalledProcessError:
                pass
        print(f"{'ok ' if r['ok'] else 'REV'} {s.get('note', s['to'])}: gas {r['gas']}"
              + ("" if r["ok"] else f" {r['output']} {why}")
              + f"  https://dashboard.tenderly.co/{T.ACCOUNT}/{T.PROJECT}/simulator/{r['id']}")
        ok &= r["ok"]
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
