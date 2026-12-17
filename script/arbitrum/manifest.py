#!/usr/bin/env python3
"""Deployment manifest (deployments/arbitrum-*.json): validate it, or print one scalar for shell use.
  manifest.py validate FILE        required keys and types, addresses, bands, unique symbols, collateral vs the assets file
  manifest.py get FILE PATH        print a scalar, e.g. hubs.0.address (lists by index)
"""
import json, os, re, sys

ADDR = re.compile(r"0x[0-9a-fA-F]{40}$")


# shape wrappers: opt = null allowed, plan = null allowed when deployment.status is "planned", may = key may be absent
def opt(t): return ("opt", t)
def plan(t): return ("plan", t)
def may(t): return ("may", t)


# key -> type, "a" (address) or a dict of keys; numbers that are intent values may be null (opt(int))
N = opt(int)
SHAPE = {
    "_comment": str, "schema": int, "name": str, "chainId": int, "assets": str,
    "deployment": {"design": str, "deployedAt": plan(str), "deployBlock": plan(int), "commit": plan(str), "mode": str, "status": str},
    "accounts": dict, "external": dict,
    "roles": {"oracleAdmin": opt("a"), "oracleKeeper": opt("a"), "adapterAdmin": opt("a"), "routerGovernor": opt("a"),
              "vaultGovernor": opt("a"), "interestFeeReceiver": opt("a"), "originationFeeReceiver": opt("a"),
              "P1": {"DEFAULT_ADMIN_ROLE": opt("a"), "GUARDIAN_ROLE": opt("a"), "DENYLISTER_ROLE": opt("a")},
              "P2": may({"DEFAULT_ADMIN_ROLE": opt("a"), "GUARDIAN_ROLE": opt("a"), "SCHEDULER_ROLE": opt("a"), "DENYLISTER_ROLE": opt("a")})},
    "oracle": {"address": plan("a"), "adapter": plan("a"), "maxPriceAge": N, "anchorWindow": N},
    "router": plan("a"), "usdcUsdOracle": plan("a"),
    "irm": {"address": plan("a"), "baseRate": N, "slope1": N, "slope2": N, "kink": N},
    "p1": {"address": plan("a"), "maxFeeBps": N, "maxPauseSec": N, "sanctions": plan("a")},
    "p2": may({"address": plan("a"), "maxWindowSec": N, "maxWindowsPerDay": N, "maxPauseSec": N, "groups": dict, "installed": bool}),
    "bands": dict,
    "stages": may(dict),
    "stage": may({"id": str, "at": str, "block": int}),
    "hubs": list,
}
BAND = {"borrowLtv": N, "liqLtv": N, "breakerBps": N, "cumCapBps": N}
HUB = {"id": str, "issuer": str, "address": plan("a"), "hookOps": N, "escrowHook": {"target": opt("a"), "ops": N},
       "supplyCapUsdc": N, "borrowCapUsdc": N, "interestFeeBps": N, "maxLiqDiscountBps": N, "liqCoolOffSec": N,
       "feeReceiver": opt("a"), "p1": {"feeBps": N, "limitUsdc6": N, "windowSec": N, "flash": N, "feeReceiver": opt("a")},
       "escrowCapTokens": N, "defaultBand": str, "collateral": list}
STAGE = {"hubHookOps": N, "p1FeeBps": N, "escrowHook": {"target": opt("a"), "ops": N}, "originationFeeReceiver": opt("a")}
COLL = {"symbol": str, "ticker": str, "issuer": str, "asset": plan("a"), "token": plan("a"), "escrow": plan("a"),
        "band": plan(str), "capTokens": may(N)}
PLANNED = False


def check(v, shape, path, errs):
    if isinstance(shape, tuple):
        kind, inner = shape
        if v is None and (kind == "opt" or (kind == "plan" and PLANNED)):
            return
        return check(v, inner, path, errs)
    if isinstance(shape, dict):
        if not isinstance(v, dict):
            return errs.append(f"{path}: want object")
        for k, s in shape.items():
            if k not in v:
                if not (isinstance(s, tuple) and s[0] == "may"):
                    errs.append(f"{path}.{k}: missing")
            else:
                check(v[k], s, f"{path}.{k}", errs)
    elif shape == "a":
        if not (isinstance(v, str) and ADDR.match(v)):
            errs.append(f"{path}: not an address ({v!r})")
    elif not isinstance(v, shape) or (shape is int and isinstance(v, bool)):
        errs.append(f"{path}: want {shape.__name__}")


def validate(f):
    global PLANNED
    errs = []
    m = json.load(open(f))
    PLANNED = m.get("deployment", {}).get("status") == "planned"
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
            if c.get("band") is not None and c.get("band") not in m.get("bands", {}):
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
        missing = toks - {c["token"].lower() for h in m.get("hubs", []) for c in h.get("collateral", []) if c.get("token")}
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
