#!/usr/bin/env python3
"""Stage every event the POP-78 monitor must catch as a Tenderly simulation and save the logs as fixtures.

Stateless simulations against the latest Arbitrum block (no VNet, nothing broadcast). Each case impersonates the real
role holder (Tenderly needs no signature), so the logs are exactly what the chain would emit. Output: one JSON with,
per case, the call, success, the decoded-enough raw logs (address, topics, data), the Tenderly simulation id and the
alert the monitor should raise. Feed it to the monitor's tests (POP-78 section 0 and section 1, Reality items).

  script/arbitrum/tenderly-alert-fixtures.py [--out docs/arbitrumTest/data/tenderly/alert-fixtures.json]
"""
import argparse, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import tenderly as T  # noqa: E402

E = dict(os.environ, FOUNDRY_DISABLE_NIGHTLY_WARNING="1")


def cd(sig, *args):
    return subprocess.check_output(["cast", "calldata", sig, *map(str, args)], text=True, env=E).strip()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default="docs/arbitrumTest/data/tenderly/alert-fixtures.json")
    a = ap.parse_args()
    m = json.load(open("deployments/arbitrum-c.json"))
    hub = m["hubs"][0]
    W, ORACLE, ROUTER, HUB = m["accounts"]["devWallet"], m["oracle"]["address"], m["router"], hub["address"]
    KEEPER = m["roles"]["oracleKeeper"]
    raapl = next(x for x in hub["collateral"] if x["symbol"] == "rAAPL")
    RAAPL, E_RAAPL = raapl["token"], raapl["escrow"]
    # Reality roles (Reality.md, controls table)
    ADMIN_SAFE = "0xE6568007dB6E9188798AE0b65e5532F14a1ABcBB"
    BEACON_SAFE = "0x7fD7A3Af05065fceEBbDa0B021206943423e4fdc"
    OPERATOR = "0x6C5b3FdAB92BD311206e873806cB30E21cd11f00"
    CREATOR = "0xdf8f9E822C2A70A175344c6E916202f9dDDaC62B"
    BEACON = "0x9a570740FaF9C77255e389a7BcCB7D460A5f4948"
    IMPL = "0x752C8073033046898aF127b3C78210E0D6e6C764"
    REGISTRY = "0xd01f8AA971A3f4d13d52299bDD30225B1D7F40F1"
    RBITI = "0xbfd9398fb53e56c73fc61f5c72dc52db040bf5de"
    RCYPH = "0x1589859861c5cffc21e55b53b66b396bd038f7b6"
    price = int(T.simulate(T.tx(W, ORACLE, "0x41976e09" + T.word(RAAPL).hex()))["output"], 16)

    cases = [
        # POP-78 section 0: Poppie admin and governance (instance C roles; production: Oracle Safe / MS_OPS)
        ("oracle.adminSetPrice", "page", "oracle_admin_call", [(W, ORACLE, cd("adminSetPrice(address,uint128)", RAAPL, price // 2))]),
        ("oracle.setAssetThresholds", "page", "oracle_admin_call", [(W, ORACLE, cd("setAssetThresholds(address,uint16,uint16)", RAAPL, 5000, 6000))]),
        ("oracle.setMaxPriceAge", "page", "oracle_admin_call", [(W, ORACLE, cd("setMaxPriceAge(uint256)", 7 * 86400))]),
        ("oracle.setKeeper", "page", "oracle_admin_call", [(W, ORACLE, cd("setKeeper(address)", "0x000000000000000000000000000000000000dEaD"))]),
        ("oracle.transferAdmin", "page", "oracle_admin_call", [(W, ORACLE, cd("transferAdmin(address)", "0x000000000000000000000000000000000000dEaD"))]),
        ("oracle.pauseAssets by keeper", "page", "keeper_pause", [(KEEPER, ORACLE, cd("pauseAssets(address[])", f"[{RAAPL}]"))]),
        ("router.govSetConfig", "page", "router_config_change", [(W, ROUTER, cd("govSetConfig(address,address,address)", RAAPL, "0x0000000000000000000000000000000000000348", "0x000000000000000000000000000000000000dEaD"))]),
        ("hub.setHookConfig (hook removed)", "page", "hook_change", [(W, HUB, cd("setHookConfig(address,uint32)", "0x0000000000000000000000000000000000000000", 0))]),
        ("hub.setCaps", "alert", "cap_change", [(W, HUB, cd("setCaps(uint16,uint16)", 0, 0))]),
        # POP-78 section 1 / POP-99: Reality issuer events
        ("reality.delist (listed name)", "page", "reality_delisted", [(ADMIN_SAFE, RAAPL, cd("delist()"))]),
        ("reality.delist then relist", "alert", "reality_relisted", [(ADMIN_SAFE, RAAPL, cd("delist()")), (ADMIN_SAFE, RAAPL, cd("relist()"))]),
        ("reality.freezeAccount (Poppie escrow)", "page", "reality_escrow_frozen", [(ADMIN_SAFE, RAAPL, cd("freezeAccount(address[])", f"[{E_RAAPL}]"))]),
        ("reality.pause (operator)", "page", "reality_paused", [(OPERATOR, RAAPL, cd("pause()"))]),
        ("reality.setActionOracle (registry replaced)", "page", "reality_control_changed", [(ADMIN_SAFE, RAAPL, cd("setActionOracle(address)", "0x000000000000000000000000000000000000dEaD"))]),
        ("reality.beacon upgradeTo", "page", "reality_control_changed", [(BEACON_SAFE, BEACON, cd("upgradeTo(address)", IMPL))]),
        ("reality.registry setExpirationDuration (creator EOA)", "page", "reality_control_changed", [(CREATOR, REGISTRY, cd("setExpirationDuration(uint256,uint256)", 7 * 86400, 10368000))]),
        ("reality.duplicate rebase executed (rBITI 0x928e)", "page", "unexplained_multiplier_change", [(ADMIN_SAFE, RBITI, cd("rebase(bytes32,uint32,uint32)", "0x928eae73243dce2952fd9165c83809ab5b9a38718962df896348f5ba8aea893c", 20000, 10000))]),
        ("reality.rebase before effective time (rCYPH)", "alert", "registry_action_executed_early", [(ADMIN_SAFE, RCYPH, cd("rebase(bytes32,uint32,uint32)", "0x9d2da676b2b011714001ba543e4099480be4a7ae296915268aff8b60278c7732", 100000, 10000))]),
    ]
    out = []
    for name, sev, code, steps in cases:
        txs = [T.tx(f, t, data) for f, t, data in steps]
        rs = T.bundle(txs, save=True) if len(txs) > 1 else [T.simulate(txs[0], save=True)]
        r = rs[-1]
        logs = []
        for l in r["logs"]:
            raw = l.get("raw") or {}
            logs.append({"address": raw.get("address"), "topics": raw.get("topics"), "data": raw.get("data"),
                         "name": l.get("name")})
        out.append({"case": name, "severity": sev, "alert": code, "ok": all(x["ok"] for x in rs),
                    "sim": [x["id"] for x in rs], "block": r["block"], "calls": [{"from": f, "to": t, "data": data} for f, t, data in steps],
                    "error": None if r["ok"] else (r["error"], r["output"]), "logs": logs})
        print(f"{'ok ' if r['ok'] else 'REV'} {name:<52} {len(logs)} logs  {', '.join(sorted({l['name'] or '?' for l in logs}))}"
              + ("" if r["ok"] else f"  {r['error']} {r['output']}"))
    os.makedirs(os.path.dirname(a.out), exist_ok=True)
    json.dump({"generated_at_block": out[0]["block"], "cases": out}, open(a.out, "w"), indent=1)
    print("wrote", a.out)


if __name__ == "__main__":
    main()
