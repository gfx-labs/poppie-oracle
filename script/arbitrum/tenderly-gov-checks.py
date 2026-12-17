#!/usr/bin/env python3
"""POP-14 B1/B3 on live state: Euler's GovernorAccessControlEmergencyV2, deployed through Euler's own Arbitrum factory,
governing instance C's hub. Tenderly bundles only (no VNet, nothing broadcast).

Each case is one bundle: [factory.deploy(suite) -> hub.setGovernorAdmin(governor) by C's governor -> the call under
test (-> follow-up)]. Calls to the governor carry the vault address appended (GovernorAccessControlV2 fallback).
Guardian G holds the three emergency roles; P is proposer/canceller/executor on both timelocks.

  script/arbitrum/tenderly-gov-checks.py [--out docs/arbitrumTest/data/tenderly/gov-checks.json]
"""
import argparse, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import tenderly as T  # noqa: E402

E = dict(os.environ, FOUNDRY_DISABLE_NIGHTLY_WARNING="1")
FACTORY = "0x41DDA0f023b248Ace3533422127ebcB0786d6717"  # euler-interfaces addresses/42161 governorAccessControlEmergencyFactoryV2
G = "0x000000000000000000000000000000000000a11c"  # guardian
P = "0x000000000000000000000000000000000000b0b0"  # timelock proposer/executor
X = "0x000000000000000000000000000000000000beef"  # nobody
OP_ALL = (1 << 15) - 1


def cd(sig, *args):
    return subprocess.check_output(["cast", "calldata", sig, *map(str, args)], text=True, env=E).strip()


def amount_cap(usd6):
    """EVK AmountCap encoding: (mantissa << 6) | exponent, value = mantissa * 10^exp / 100."""
    exp, m = 2, usd6
    while m >= 1024:
        m //= 10
        exp += 1
    return (m << 6) | exp


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default="docs/arbitrumTest/data/tenderly/gov-checks.json")
    a = ap.parse_args()
    m = json.load(open("deployments/arbitrum-c.json"))
    W, hub = m["accounts"]["devWallet"], m["hubs"][0]
    HUB = hub["address"]
    ESC = next(x for x in hub["collateral"] if x["symbol"] == "rAAPL")["escrow"]
    tl = f"(86400,[{P}],[{P}],[{P}])"
    deploy = cd("deploy((uint256,address[],address[],address[]),(uint256,address[],address[],address[]),address[])",
                tl, tl, f"[{G}]")
    # 1) addresses of the suite at the latest block
    r = T.simulate(T.tx(W, FACTORY, deploy))
    assert r["ok"], r
    out = r["output"][2:]
    admin_tl, wild_tl, gov = ("0x" + out[i * 64 + 24:(i + 1) * 64] for i in range(3))
    print(f"suite (simulated): admin timelock {admin_tl}, wildcard timelock {wild_tl}, governor {gov}")
    blk = r["block"]
    # factory rejects delays under 1 day (D12 wants no timelock at launch)
    r0 = T.simulate(T.tx(W, FACTORY, cd(
        "deploy((uint256,address[],address[],address[]),(uint256,address[],address[],address[]),address[])",
        f"(0,[{P}],[{P}],[{P}])", f"(0,[{P}],[{P}],[{P}])", f"[{G}]")), block=blk)

    def via_gov(frm, inner):
        return T.tx(frm, gov, inner + HUB[2:].lower())

    setup = [T.tx(W, FACTORY, deploy), T.tx(W, HUB, cd("setGovernorAdmin(address)", gov))]
    ltv = subprocess.check_output(["cast", "call", HUB, "LTVFull(address)(uint16,uint16,uint16,uint48,uint32)", ESC,
                                   "--rpc-url", T.env("ARBITRUM_RPC_URL") or "https://arb-mainnet.g.alchemy.com/v2/" + T.env("ALCHEMY_API_KEY")],
                                  text=True, env=E).split()
    borrow_ltv, liq_ltv = int(ltv[0]), int(ltv[1])
    caps = [int(x) for x in subprocess.check_output(["cast", "call", HUB, "caps()(uint16,uint16)", "--rpc-url",
                                                     T.env("ARBITRUM_RPC_URL") or "https://arb-mainnet.g.alchemy.com/v2/" + T.env("ALCHEMY_API_KEY")],
                                                    text=True, env=E).split() if x.isdigit()]
    cases = [
        ("B1 guardian lowers borrow LTV (liq LTV unchanged)", True, [via_gov(G, cd("setLTV(address,uint16,uint16,uint32)", ESC, borrow_ltv - 1000, liq_ltv, 0))]),
        ("B1 guardian lowers liquidation LTV", False, [via_gov(G, cd("setLTV(address,uint16,uint16,uint32)", ESC, borrow_ltv, liq_ltv - 1000, 0))]),
        ("B1 guardian raises borrow LTV", False, [via_gov(G, cd("setLTV(address,uint16,uint16,uint32)", ESC, borrow_ltv + 500, liq_ltv, 0))]),
        ("B1 guardian lowers supply and borrow caps", True, [via_gov(G, cd("setCaps(uint16,uint16)", amount_cap(500 * 10 ** 6), amount_cap(100 * 10 ** 6)))]),
        ("B1 guardian raises caps", False, [via_gov(G, cd("setCaps(uint16,uint16)", amount_cap(5000 * 10 ** 6), caps[1]))]),
        ("B1/B3 guardian disables all ops (hook 0, OP_MAX-1)", True, [via_gov(G, cd("setHookConfig(address,uint32)", "0x0000000000000000000000000000000000000000", OP_ALL))]),
        ("B3 after the emergency disable, repay reverts (E_OperationDisabled)", False,
         [via_gov(G, cd("setHookConfig(address,uint32)", "0x0000000000000000000000000000000000000000", OP_ALL)),
          T.tx(W, HUB, cd("repay(uint256,address)", 1, W), overrides=T.usdc_balance_override(W, 10 ** 6))]),
        ("B3 guardian cannot undo the disable (hook 0, 0)", False,
         [via_gov(G, cd("setHookConfig(address,uint32)", "0x0000000000000000000000000000000000000000", OP_ALL)),
          via_gov(G, cd("setHookConfig(address,uint32)", "0x0000000000000000000000000000000000000000", 0))]),
        ("B1 non-guardian emergency call", False, [via_gov(X, cd("setCaps(uint16,uint16)", amount_cap(500 * 10 ** 6), amount_cap(100 * 10 ** 6)))]),
        ("B1 timelock proposer calls the governor directly (must go through the timelock)", False, [via_gov(P, cd("setCaps(uint16,uint16)", amount_cap(5000 * 10 ** 6), caps[1]))]),
        ("Admin timelock schedules a cap raise (1 day min delay)", True,
         [T.tx(P, wild_tl, cd("schedule(address,uint256,bytes,bytes32,bytes32,uint256)", gov, 0,
                              cd("setCaps(uint16,uint16)", amount_cap(5000 * 10 ** 6), caps[1]) + HUB[2:].lower(),
                              "0x" + "00" * 32, "0x" + "00" * 32, 86400))]),
    ]
    res = {"block": blk, "governor": gov, "admin_timelock": admin_tl, "wildcard_timelock": wild_tl,
           "factory_min_delay_0": {"ok": r0["ok"], "error": r0["error"], "output": r0["output"]}, "cases": []}
    print(f"factory with minDelay 0: {'accepted' if r0['ok'] else 'REVERTS ' + str(r0['output'])}")
    for name, expect_ok, steps in cases:
        rs = T.bundle(setup + steps, block=blk, save=True)
        assert rs[0]["ok"] and rs[1]["ok"], f"setup failed: {rs[0]['error']} {rs[1]['error']}"
        last = rs[-1]
        passed = last["ok"] == expect_ok and all(x["ok"] for x in rs[2:-1])
        err = None if last["ok"] else (last["output"] or last["error"])
        res["cases"].append({"case": name, "expect_ok": expect_ok, "ok": last["ok"], "pass": passed, "error": err,
                             "sims": [x["id"] for x in rs]})
        print(f"{'PASS' if passed else 'FAIL'} {name}: {'ok' if last['ok'] else 'reverts ' + str(err)[:12]}  sim {last['id']}")
    json.dump(res, open(a.out, "w"), indent=1)
    print("wrote", a.out)


if __name__ == "__main__":
    main()
