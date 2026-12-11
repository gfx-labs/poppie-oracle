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
MODE=live also writes the instance into deployments/arbitrum.json as "C-v2".
"""
import argparse, datetime, json, sys

ASSETS = "deployments/arbitrum-reality-assets.json"
REGISTRY = "deployments/arbitrum.json"
ZERO = "0x0000000000000000000000000000000000000000"
DESIGN = ("v2, Reality only (POP-98): audited oracle + adapter, stock Euler, P1 HubGuard on the hub, P2 EscrowGuard "
          "on every escrow; every rToken with a production Data Streams feed listed (coverage only); no P3-P5")


def load_instance(path):
    return json.load(open(path)) if path else json.load(open(REGISTRY))["instances"]["C-v2"]


def lists(a):
    assets = json.load(open(ASSETS))["assets"]
    prices = json.load(open(a.prices))
    have = {}
    if a.instance or not a.fresh:
        have = {x["token"].lower(): x["escrow"] for x in load_instance(a.instance)["collateral"] if x["issuer"] == "reality"}
    print("ASSETS=" + ",".join(x["token"] for x in assets))
    print("ESCROWS=" + ",".join(have.get(x["token"].lower(), ZERO) for x in assets))
    print("PRICES18=" + ",".join(prices.get(x["ticker"], "0") for x in assets))
    print(f"{len(assets)} names: {sum(1 for x in assets if x['token'].lower() in have)} listed already, "
          f"{sum(1 for x in assets if x['ticker'] in prices)} with a price", file=sys.stderr)


def collateral(escrows_txt):
    a = {x["token"].lower(): x for x in json.load(open(ASSETS))["assets"]}
    out = []
    for line in open(escrows_txt):
        p = line.split()
        if not p or p[0] != "ESCROW":
            continue
        x = a[p[1].lower()]
        out.append({"symbol": x["symbol"], "ticker": x["ticker"], "issuer": "reality", "asset": x["token"],
                    "token": x["token"], "feeds": x["feeds"], "feedV8": x["feeds"].get("single", ""),
                    "escrow": p[2], "seeded": p[3] == "true"})
    return out


def dropped(inst, today):
    """Reality collateral on the instance whose token left the asset list: kept, marked retired."""
    d = json.load(open(ASSETS))
    live = {x["token"].lower() for x in d["assets"]}
    why = d.get("excluded", {})
    return [dict(x, retired=x.get("retired") or f"{today}: dropped from the asset list "
                 f"({why.get(x['ticker'], 'no longer listed')}); caps 0, oracle asset paused")
            for x in inst["collateral"] if x["issuer"] == "reality" and x["token"].lower() not in live]


def retire_list(a):
    """Shell-sourceable RETIRE_*: Backed plus dropped Reality names."""
    inst = load_instance(a.instance)
    r = [x for x in inst["collateral"] if x["issuer"] == "backed"] + dropped(inst, "")
    print("RETIRE_ASSETS=" + ",".join(x["asset"] for x in r))
    print("RETIRE_ESCROWS='" + " ".join(x["escrow"] for x in r) + "'")
    print("RETIRE_NAMES='" + " ".join(x["symbol"] for x in r) + "'")


def record(a):
    today = datetime.date.today().isoformat()
    reality = collateral(a.escrows)
    if a.new:
        inst = {
            "deployedAt": today, "deployBlock": int(a.deploy_block), "commit": a.commit, "mode": a.mode, "status": "active",
            "roles": {"oracleAdmin": "devWallet", "oracleKeeper": a.keeper, "adapterAdmin": "devWallet",
                      "routerGovernor": "devWallet", "vaultGovernor": "devWallet", "interestFeeReceiver": "devWallet",
                      "originationFeeReceiver": "okuAgent",
                      "P1": {"DEFAULT_ADMIN_ROLE": "devWallet", "GUARDIAN_ROLE": "devWallet", "DENYLISTER_ROLE": "devWallet"},
                      "P2": {"DEFAULT_ADMIN_ROLE": "devWallet", "GUARDIAN_ROLE": "devWallet", "SCHEDULER_ROLE": "devWallet",
                             "DENYLISTER_ROLE": "devWallet"}},
            "params": {"P1": {"maxFeeBps": 100, "feeBps": 50, "limitUsdc6": 10000000, "limitWindowSec": 3600, "flash": "off",
                              "maxPauseSec": 86400, "hookOps": 20579},
                       "P2": {"maxWindowSec": 3600, "maxWindowsPerDay": 3, "maxPauseSec": 86400, "hookOps": 63,
                              "skimDisabled": "all escrows"},
                       "oracle": {"maxPriceAge": int(a.max_price_age), "anchorWindow": 86400, "breakerBps": 2000, "cumCapBps": 3000},
                       "hub": {"supplyCapUsdc": 1000, "borrowCapUsdc": 500, "borrowLtv": 5000, "liqLtv": 6000,
                               "maxLiqDiscountBps": 1500, "interestFeeBps": 1000}},
            "oracle": a.oracle, "adapter": a.adapter,
        }
        for line in open(a.new):
            p = line.split()
            if p and p[0] == "ADDR" and p[1] in ("usdcUsdOracle", "router", "irm", "hub", "P1_HubGuard", "P2_EscrowGuard"):
                inst[p[1]] = p[2]
        backed = []
    else:
        inst = load_instance(a.instance)
        backed = [dict(x, retired=x.get("retired") or f"{today}: Reality only (POP-98); caps 0, oracle asset paused")
                  for x in inst["collateral"] if x["issuer"] == "backed"]
        backed += dropped(inst, today)
    inst.setdefault("design", DESIGN)  # c-stage.sh owns it after a stage change
    inst["roles"]["P2"]["groups"] = {"reality": "0x0000000000000000000000000000000000000002"}
    if backed:
        inst["roles"]["P2"]["groups"]["backed (retired)"] = "0x0000000000000000000000000000000000000001"
    inst.setdefault("params", {})["escrow"] = {"supplyCapTokens": "10 when seeded; 0 until seeded"}
    inst["collateral"] = backed + reality
    inst["escrows"] = {x["symbol"]: x["escrow"] for x in inst["collateral"]}
    json.dump(inst, open(a.instance_out, "w"), indent=2)
    if a.mode == "live":
        d = json.load(open(REGISTRY))
        d["instances"]["C-v2"] = inst
        json.dump(d, open(REGISTRY, "w"), indent=2)
        print(f"wrote {REGISTRY} C-v2")
    print(f"wrote {a.instance_out}: {len(reality)} Reality ({sum(x['seeded'] for x in reality)} seeded), "
          f"{len(backed)} retired (Backed and dropped Reality names)")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--prices")
    ap.add_argument("--instance", help="instance JSON (default: deployments/arbitrum.json C-v2)")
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
