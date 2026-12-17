#!/usr/bin/env python3
"""Helpers for the Reality listing scripts (deploy-c.sh, c-reality-only.sh).

Lists for script-lending/ListRealityArb.s.sol (shell-sourceable on stdout):
  reality-lists.py --prices PRICES.json [--instance INSTANCE.json]
    ASSETS / ESCROWS (existing escrow per rToken from the instance, else zero) / PRICES18 (0 = no price),
    one entry per asset in deployments/arbitrum-reality-assets.json.

Instance record (after ListRealityArb; its "ESCROW <token> <escrow> <seeded>" lines in --escrows):
  reality-lists.py --instance-out OUT --mode fork|live --escrows ESCROWS.txt [--instance INSTANCE.json]
      update an existing instance: Backed collateral kept, marked retired; Reality collateral rewritten,
      and a Reality name no longer in the asset list (its "excluded" reason) kept, marked retired
  reality-lists.py --retire [--instance INSTANCE.json]
    RETIRE_ASSETS / RETIRE_ESCROWS / RETIRE_NAMES for c-reality-only.sh step 1: Backed plus dropped Reality names
  reality-lists.py --instance-out OUT --mode fork|live --escrows ESCROWS.txt --new ADDRESSES.txt \
      --oracle .. --adapter .. --keeper .. --max-price-age .. --commit .. --deploy-block ..
      a fresh instance from DeployV2Arb's "ADDR" lines
Instance files are manifests (deployments/arbitrum-c.json, see script/arbitrum/manifest.py). A fresh instance starts from the
committed manifest and gets only addresses, deployment block/commit/mode and collateral; --max-price-age is accepted but intent
(oracle.maxPriceAge) is read from the manifest. MODE=live also writes the instance into deployments/arbitrum-c.json.
"""
import argparse, datetime, json, sys

ASSETS = "deployments/arbitrum-reality-assets.json"
MANIFEST = "deployments/arbitrum-c.json"
ZERO = "0x0000000000000000000000000000000000000000"


def load_instance(path):
    return json.load(open(path or MANIFEST))


def coll(inst):
    return inst["hubs"][0]["collateral"]


def lists(a):
    assets = json.load(open(ASSETS))["assets"]
    prices = json.load(open(a.prices))
    have = {}
    if a.instance or not a.fresh:
        have = {x["token"].lower(): x["escrow"] for x in coll(load_instance(a.instance)) if x["issuer"] == "reality"}
    print("ASSETS=" + ",".join(x["token"] for x in assets))
    print("ESCROWS=" + ",".join(have.get(x["token"].lower(), ZERO) for x in assets))
    print("PRICES18=" + ",".join(prices.get(x["ticker"], "0") for x in assets))
    print(f"{len(assets)} names: {sum(1 for x in assets if x['token'].lower() in have)} listed already, "
          f"{sum(1 for x in assets if x['ticker'] in prices)} with a price", file=sys.stderr)


def collateral(escrows_txt, bands):
    a = {x["token"].lower(): x for x in json.load(open(ASSETS))["assets"]}
    out = []
    for line in open(escrows_txt):
        p = line.split()
        if not p or p[0] != "ESCROW":
            continue
        x = a[p[1].lower()]
        out.append({"symbol": x["symbol"], "ticker": x["ticker"], "issuer": "reality", "asset": x["token"],
                    "token": x["token"], "feeds": x["feeds"], "feedV8": x["feeds"].get("single", ""),
                    "escrow": p[2], "seeded": p[3] == "true", "band": bands.get(x["token"].lower(), "C")})
    return out


def dropped(inst, today):
    """Reality collateral on the instance whose token left the asset list: kept, marked retired."""
    d = json.load(open(ASSETS))
    live = {x["token"].lower() for x in d["assets"]}
    why = d.get("excluded", {})
    return [dict(x, retired=x.get("retired") or f"{today}: dropped from the asset list "
                 f"({why.get(x['ticker'], 'no longer listed')}); caps 0, oracle asset paused")
            for x in coll(inst) if x["issuer"] == "reality" and x["token"].lower() not in live]


def retire_list(a):
    """Shell-sourceable RETIRE_*: Backed plus dropped Reality names."""
    inst = load_instance(a.instance)
    r = [x for x in coll(inst) if x["issuer"] == "backed"] + dropped(inst, "")
    print("RETIRE_ASSETS=" + ",".join(x["asset"] for x in r))
    print("RETIRE_ESCROWS='" + " ".join(x["escrow"] for x in r) + "'")
    print("RETIRE_NAMES='" + " ".join(x["symbol"] for x in r) + "'")


def record(a):
    today = datetime.date.today().isoformat()
    inst = load_instance(a.instance if not a.new else None)  # fresh: the committed manifest is the template
    bands = {x["token"].lower(): x["band"] for x in coll(inst)}
    reality = collateral(a.escrows, bands)
    if a.new:
        inst["deployment"].update(deployedAt=today, deployBlock=int(a.deploy_block), commit=a.commit, mode=a.mode)
        inst["oracle"].update(address=a.oracle, adapter=a.adapter)
        if a.keeper:
            inst["roles"]["oracleKeeper"] = a.keeper
        where = {"usdcUsdOracle": (inst, "usdcUsdOracle"), "router": (inst, "router"), "irm": (inst["irm"], "address"),
                 "hub": (inst["hubs"][0], "address"), "P1_HubGuard": (inst["p1"], "address"), "P2_EscrowGuard": (inst["p2"], "address")}
        old_p2 = inst["p2"]["address"]
        for line in open(a.new):
            p = line.split()
            if p and p[0] == "ADDR" and p[1] in where:
                d, k = where[p[1]]
                d[k] = p[2]
        for h in (inst["hubs"][0], *inst["stages"].values()):  # P2 is the escrow hook target in S0
            if (h["escrowHook"]["target"] or "").lower() == old_p2.lower():
                h["escrowHook"]["target"] = inst["p2"]["address"]
        backed = []
    else:
        backed = [dict(x, retired=x.get("retired") or f"{today}: Reality only (POP-98); caps 0, oracle asset paused")
                  for x in coll(inst) if x["issuer"] == "backed"]
        backed += dropped(inst, today)
    inst["hubs"][0]["collateral"] = backed + reality
    open(a.instance_out, "w").write(json.dumps(inst, indent=2) + "\n")
    if a.mode == "live":
        open(MANIFEST, "w").write(json.dumps(inst, indent=2) + "\n")
        print(f"wrote {MANIFEST}")
    print(f"wrote {a.instance_out}: {len(reality)} Reality ({sum(x['seeded'] for x in reality)} seeded), "
          f"{len(backed)} retired (Backed and dropped Reality names)")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--prices")
    ap.add_argument("--instance", help="instance manifest (default: deployments/arbitrum-c.json)")
    ap.add_argument("--fresh", action="store_true", help="lists for a new instance: no existing escrows")
    ap.add_argument("--instance-out")
    ap.add_argument("--mode", default="fork")
    ap.add_argument("--escrows")
    ap.add_argument("--new", help="DeployV2Arb ADDR lines: write a fresh instance")
    ap.add_argument("--retire", action="store_true", help="print RETIRE_* for c-reality-only.sh step 1")
    for k in ("oracle", "adapter", "keeper", "max-price-age", "commit", "deploy-block"):
        ap.add_argument("--" + k)
    a = ap.parse_args()
    if a.retire:
        retire_list(a)
    elif a.prices:
        lists(a)
    elif a.instance_out:
        record(a)
    else:
        ap.error("--prices or --instance-out")


if __name__ == "__main__":
    main()
