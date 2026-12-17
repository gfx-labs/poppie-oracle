#!/usr/bin/env python3
"""Deployment manifest (deployments/arbitrum-c.json): validate it, or print one scalar for shell use.
  manifest.py validate FILE        required keys and types, addresses, bands, unique symbols, collateral vs the assets file
  manifest.py get FILE PATH        print a scalar, e.g. hubs.0.address (lists by index)
"""
import json, os, re, sys

ADDR = re.compile(r"0x[0-9a-fA-F]{40}$")
# key -> type (or dict of keys); None allowed where the value may be an address or null
SHAPE = {
    "_comment": str, "schema": int, "name": str, "chainId": int, "assets": str,
    "deployment": {"design": str, "deployedAt": str, "deployBlock": int, "commit": str, "mode": str, "status": str},
    "accounts": dict, "external": dict,
    "roles": {"oracleAdmin": "a?", "oracleKeeper": "a?", "adapterAdmin": "a?", "routerGovernor": "a?", "vaultGovernor": "a?",
              "interestFeeReceiver": "a?", "originationFeeReceiver": "a?",
              "P1": {"DEFAULT_ADMIN_ROLE": "a?", "GUARDIAN_ROLE": "a?", "DENYLISTER_ROLE": "a?"},
              "P2": {"DEFAULT_ADMIN_ROLE": "a?", "GUARDIAN_ROLE": "a?", "SCHEDULER_ROLE": "a?", "DENYLISTER_ROLE": "a?"}},
    "oracle": {"address": "a", "adapter": "a", "maxPriceAge": int, "anchorWindow": int},
    "router": "a", "usdcUsdOracle": "a",
    "irm": {"address": "a", "baseRate": int, "slope1": int, "slope2": int, "kink": int},
    "p1": {"address": "a", "maxFeeBps": int, "maxPauseSec": int, "sanctions": "a"},
    "p2": {"address": "a", "maxWindowSec": int, "maxWindowsPerDay": int, "maxPauseSec": int, "groups": dict, "installed": bool},
    "bands": dict,
    "stages": dict,
    "stage": {"id": str, "at": str, "block": int},
    "hubs": list,
}
BAND = {"borrowLtv": int, "liqLtv": int, "breakerBps": int, "cumCapBps": int}
HUB = {"id": str, "issuer": str, "address": "a", "hookOps": int, "escrowHook": {"target": "a?", "ops": int},
       "supplyCapUsdc": int, "borrowCapUsdc": int, "interestFeeBps": int, "maxLiqDiscountBps": int, "liqCoolOffSec": int,
       "feeReceiver": "a?", "p1": {"feeBps": int, "limitUsdc6": int, "windowSec": int, "flash": int, "feeReceiver": "a?"},
       "escrowCapTokens": int, "defaultBand": str, "collateral": list}
STAGE = {"hubHookOps": int, "p1FeeBps": int, "escrowHook": {"target": "a?", "ops": int}, "originationFeeReceiver": "a?"}
COLL = {"symbol": str, "ticker": str, "issuer": str, "asset": "a", "token": "a", "escrow": "a", "band": str}


def check(v, shape, path, errs):
    if isinstance(shape, dict):
        if not isinstance(v, dict):
            return errs.append(f"{path}: want object")
        for k, s in shape.items():
            if k not in v:
                errs.append(f"{path}.{k}: missing")
            else:
                check(v[k], s, f"{path}.{k}", errs)
    elif shape in ("a", "a?"):
        if not (v is None and shape == "a?") and not (isinstance(v, str) and ADDR.match(v)):
            errs.append(f"{path}: not an address ({v!r})")
    elif not isinstance(v, shape) or (shape is int and isinstance(v, bool)):
        errs.append(f"{path}: want {shape.__name__}")


def validate(f):
    errs = []
    m = json.load(open(f))
    check(m, SHAPE, "$", errs)
    for sec in ("accounts", "external"):
        for k, v in m.get(sec, {}).items():
            if not ADDR.match(str(v)):
                errs.append(f"{sec}.{k}: not an address ({v!r})")
    for k, v in m.get("p2", {}).get("groups", {}).items():
        if not ADDR.match(str(v)):
            errs.append(f"p2.groups.{k}: not an address ({v!r})")
    for k, v in m.get("bands", {}).items():
        check(v, BAND, f"bands.{k}", errs)
    for k, v in m.get("stages", {}).items():
        check(v, STAGE, f"stages.{k}", errs)
    symbols = set()
    for i, h in enumerate(m.get("hubs", [])):
        check(h, HUB, f"hubs.{i}", errs)
        if h.get("defaultBand") not in m.get("bands", {}):
            errs.append(f"hubs.{i}.defaultBand {h.get('defaultBand')!r} not in bands")
        for j, c in enumerate(h.get("collateral", [])):
            p = f"hubs.{i}.collateral.{j}"
            check(c, COLL, p, errs)
            if c.get("band") not in m.get("bands", {}):
                errs.append(f"{p}: band {c.get('band')!r} not in bands")
            if c.get("symbol") in symbols:
                errs.append(f"{p}: duplicate symbol {c.get('symbol')}")
            symbols.add(c.get("symbol"))
            if not (c.get("retired") or isinstance(c.get("seeded"), bool)):
                errs.append(f"{p}: needs seeded (bool) or retired")
    assets = os.path.join(os.path.dirname(f), m.get("assets", ""))
    if os.path.isfile(assets):
        toks = {x["token"].lower() for x in json.load(open(assets))["assets"]}
        have = {c["token"].lower() for h in m.get("hubs", []) for c in h.get("collateral", [])
                if c.get("issuer") == "reality" and not c.get("retired") and isinstance(c.get("token"), str)}
        for t in sorted(have - toks):
            errs.append(f"collateral token {t} not in {m['assets']}")
        missing = toks - {c["token"].lower() for h in m.get("hubs", []) for c in h.get("collateral", [])}
        if missing:
            print(f"info: {len(missing)} names in {m['assets']} not in the manifest")
    else:
        errs.append(f"assets file {assets} not found")
    if errs:
        sys.exit("\n".join(f"{f}: {e}" for e in errs))
    print("OK", f)


def get(f, path):
    v = json.load(open(f))
    for k in path.split("."):
        v = v[int(k)] if isinstance(v, list) else v[k]
    print(json.dumps(v) if isinstance(v, (dict, list)) else "" if v is None else str(v).lower() if isinstance(v, bool) else v)


if __name__ == "__main__":
    a = sys.argv[1:]
    if len(a) == 2 and a[0] == "validate":
        validate(a[1])
    elif len(a) == 3 and a[0] == "get":
        get(a[1], a[2])
    else:
        sys.exit(__doc__)
