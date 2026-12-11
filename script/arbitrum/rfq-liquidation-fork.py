#!/usr/bin/env python3
"""POP-70 fork test (a): a liquidation on instance C and a Reality RFQ sale of the seized rToken in ONE transaction.

Local anvil fork only (no Tenderly VNet, no broadcast). Replays a real RFQ sell (default: 13.9965 rNVDA -> USDC by
EOA 0x3539..0455, tx 0x4f67..5c31, 2026-12-10 10:49 UTC) after setting up a liquidatable position on C:

  1. fork Arbitrum ~60 blocks before the sell; W (dev wallet, C's admin) supplies USDC to the hub;
  2. W's sub-account S1 escrows rNVDA and borrows through the P1 fee leg (as c-cycle.sh does);
  3. W (oracle admin) cuts rNVDA's price with adminSetPrice, so S1 is liquidatable;
  4. the sell's taker L gets the Batch7702 code (stand-in for the EIP-7702 wallets Reality's app uses) and some USDC;
  5. ONE transaction from L, at the sell's original timestamp: EVC batch [enable controller + collateral, liquidate S1,
     repay, disable controller, redeem the seized escrow shares to L] -> approve the router -> the original RFQ call.

The RFQ quote is signed for its taker (InvalidSigner for anyone else, RE-20), so only the original taker can replay it;
that is why L is the liquidator. Pass: the single transaction succeeds and L ends with USDC from Reality's payout EOA.

  script/arbitrum/rfq-liquidation-fork.py [--sell TXHASH] [--keep]
"""
import argparse, json, os, subprocess, sys, time, urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tenderly import env, mapping_slot, word, RTOKEN_BALANCE_SLOT, RTOKEN_SHARE_SCALE, USDC_BALANCE_SLOT  # noqa

E = dict(os.environ, FOUNDRY_DISABLE_NIGHTLY_WARNING="1")
USDC = "0xaf88d065e77c8cC2239327C5EDb3A432268e5831"
EVC = "0x6302ef0F34100CDDFb5489fbcB6eE1AA95CD1066"
ROUTER = "0xbc1d9760bd6ca468ca9fb5ff2cfbeac35d86c973"
PAYOUT = "0x0c4d7e3b3e85a27fb8d0397ff3be3041f706431e"
MAXU = 2 ** 256 - 1
PORT = 8561
RPC = f"http://127.0.0.1:{PORT}"


def cast(*a):
    return subprocess.check_output(["cast", *map(str, a)], text=True, env=E).strip()


def rpc(method, params, url=RPC):
    req = urllib.request.Request(url, json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode(),
                                 {"content-type": "application/json"})
    r = json.load(urllib.request.urlopen(req, timeout=120))
    if "error" in r:
        raise RuntimeError(f"{method}: {r['error']}")
    return r["result"]


def call(to, sig, *args, block="latest"):
    return cast("call", to, sig, *args, "--rpc-url", RPC, "-b", block)


def send(frm, to, data, ts=None, note=""):
    if ts is not None:
        rpc("evm_setNextBlockTimestamp", [hex(ts)])
    h = rpc("eth_sendTransaction", [{"from": frm, "to": to, "data": data, "gas": hex(15_000_000)}])
    rc = None
    for _ in range(120):
        rc = rpc("eth_getTransactionReceipt", [h])
        if rc:
            break
        time.sleep(0.5)
    if rc is None:
        raise SystemExit(f"no receipt for {note} ({h})")
    ok = rc["status"] == "0x1"
    print(f"  {'ok ' if ok else 'REVERT'} {note} (gas {int(rc['gasUsed'], 16)}) {h}")
    if not ok:
        try:
            cast("call", to, data, "--from", frm, "--rpc-url", RPC)
        except subprocess.CalledProcessError as e:
            print("   ", (e.output or "").strip()[-300:])
        raise SystemExit(f"step failed: {note}")
    return rc


def cd(sig, *args):
    return cast("calldata", sig, *args)


def set_storage(addr, slot, val):
    rpc("anvil_setStorageAt", [addr, slot, "0x" + word(val).hex()])


def run_tenderly(a, live, sell_block, ts_sell, L, data, rtok, q_amt, col, HUB, ORACLE, ESC, W, S1, AGENT):
    """Same steps as the anvil run, as one Tenderly simulate-bundle at the sell's block. State overrides on the first
    transaction: balances for W and L, and the Batch7702 code at L. Each bundle step gets the next block number."""
    import tenderly as T
    Z = "0x0000000000000000000000000000000000000000"
    code = subprocess.check_output(["forge", "inspect", "Batch7702", "deployedBytecode"], text=True,
                                   env=E).strip().splitlines()[-1]
    blk = sell_block - 1
    price = int(cast("call", ORACLE, "getPrice(address)(int256)", rtok, "--rpc-url", live, "-b", blk).split()[0])
    coll, borrow = 2 * 10 ** 16, 1_000_000
    fee = (borrow * 50 + 9999) // 10000
    seized = coll  # the whole 0.02 is seizable after a 70% price cut (anvil run: maxYield == collateral)
    ov = T.merge(T.usdc_balance_override(W, 100 * 10 ** 6), T.usdc_balance_override(L, 10 * 10 ** 6),
                 T.rtoken_balance_override(rtok, W, coll), T.rtoken_balance_override(rtok, L, q_amt - seized),
                 {L: {"code": code}})
    s1b = "[" + ",".join(f"({x},{y},0,{z})" for x, y, z in [
        (EVC, Z, cd("enableCollateral(address,address)", S1, ESC)), (EVC, Z, cd("enableController(address,address)", S1, HUB)),
        (HUB, S1, cd("borrow(uint256,address)", borrow, W)), (HUB, S1, cd("borrow(uint256,address)", fee, AGENT))]) + "]"
    lb = "[" + ",".join(f"({x},{y},0,{z})" for x, y, z in [
        (EVC, Z, cd("enableController(address,address)", L, HUB)), (EVC, Z, cd("enableCollateral(address,address)", L, ESC)),
        (HUB, L, cd("liquidate(address,address,uint256,uint256)", S1, ESC, MAXU, 0)),
        (HUB, L, cd("repay(uint256,address)", MAXU, L)), (HUB, L, cd("disableController()")),
        (ESC, L, cd("redeem(uint256,address,address)", MAXU, L, L))]) + "]"
    one = cd("exec(address[],bytes[])", "[" + ",".join([USDC, EVC, rtok, ROUTER]) + "]",
             "[" + ",".join([cd("approve(address,uint256)", HUB, MAXU), cd("batch((address,address,uint256,bytes)[])", lb),
                             cd("approve(address,uint256)", ROUTER, MAXU), data]) + "]")
    steps = [("W approves USDC", T.tx(W, USDC, cd("approve(address,uint256)", HUB, MAXU), overrides=ov, timestamp=ts_sell - 10)),
             ("hub.deposit 50 USDC", T.tx(W, HUB, cd("deposit(uint256,address)", 50 * 10 ** 6, W), timestamp=ts_sell - 10)),
             ("W approves rToken", T.tx(W, rtok, cd("approve(address,uint256)", ESC, MAXU), timestamp=ts_sell - 10)),
             ("escrow.deposit -> S1", T.tx(W, ESC, cd("deposit(uint256,address)", coll, S1), timestamp=ts_sell - 10)),
             ("S1 borrow + P1 fee", T.tx(W, EVC, cd("batch((address,address,uint256,bytes)[])", s1b), timestamp=ts_sell - 10)),
             ("adminSetPrice -70%", T.tx(W, ORACLE, cd("adminSetPrice(address,uint128)", rtok, price * 3 // 10), timestamp=ts_sell - 10)),
             ("L rToken balance before", T.tx(L, rtok, "0x70a08231" + word(L).hex(), timestamp=ts_sell - 10)),
             ("ONE tx: liquidate + repay + redeem + RFQ sell", T.tx(L, L, one, gas=5_000_000, timestamp=ts_sell)),
             ("L USDC balance", T.tx(L, USDC, "0x70a08231" + word(L).hex(), timestamp=ts_sell)),
             ("L rToken balance", T.tx(L, rtok, "0x70a08231" + word(L).hex(), timestamp=ts_sell))]
    rs = T.bundle([s for _, s in steps], block=blk, save=True)
    for (name, _), r in zip(steps, rs):
        print(f"  {'ok ' if r['ok'] else 'REVERT'} {name}: block {r['block']} gas {r['gas']} sim {r['id']}"
              + ("" if r["ok"] else f" {r['error']} {r['output']}"))
    usdc = int(rs[-2]["output"], 16) / 1e6
    left = int(rs[-1]["output"], 16) / 1e18
    print(f"result: L USDC 10 -> {usdc} ; L {col['symbol']} left {left}")
    ok = all(r["ok"] for r in rs)
    json.dump({"mode": "tenderly-bundle", "sell": a.sell, "block": blk, "taker": L, "ok": ok,
               "sims": [{"step": n, "id": r["id"], "ok": r["ok"], "gas": r["gas"]} for (n, _), r in zip(steps, rs)],
               "usdc_after": usdc, "rtoken_left": left},
              open("docs/arbitrumTest/data/tenderly/rfq-liquidation-tenderly.json", "w"), indent=1)
    return 0 if ok else 1


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--sell", default="0x4f676ff182a99e1f6ef82a1a6a7c219115036d602a4a817e15f527979e395c31")
    ap.add_argument("--keep", action="store_true", help="leave anvil running")
    ap.add_argument("--tenderly", action="store_true",
                    help="run the same sequence as one Tenderly bundle (real Arbitrum precompiles; no anvil, no VNet)")
    a = ap.parse_args()
    live = env("ARBITRUM_RPC_URL") or "https://arb-mainnet.g.alchemy.com/v2/" + env("ALCHEMY_API_KEY")
    t = json.loads(cast("tx", a.sell, "--json", "--rpc-url", live))
    sell_block = int(t["blockNumber"], 16)
    ts_sell = int(json.loads(cast("block", sell_block, "--json", "--rpc-url", live))["timestamp"], 16)
    L, data = t["from"], t["input"]
    assert t["to"].lower() == ROUTER, "this replay expects an EOA calling the RFQ router directly"
    rtok = "0x" + data[2 + 8 + 64 * 3 + 24: 2 + 8 + 64 * 4]  # word 3 of the router call: the rToken sold
    q_amt = int(data[2 + 8 + 64 * 6: 2 + 8 + 64 * 7], 16)  # word 6: amount in
    c = json.load(open("deployments/arbitrum.json"))["instances"]["C-v2"]
    col = next(x for x in c["collateral"] if x["token"].lower() == rtok.lower())
    HUB, ORACLE, ESC = c["hub"], c["oracle"], col["escrow"]
    acc = json.load(open("deployments/arbitrum.json"))["accounts"]
    W, S1, AGENT = acc["devWallet"], acc["devSub1"], acc["okuAgent"]
    fork_block = sell_block - 60
    print(f"sell {a.sell[:10]} block {sell_block} ts {ts_sell}: {col['symbol']} {q_amt / 1e18} by {L}; fork at {fork_block}")
    if a.tenderly:
        return run_tenderly(a, live, sell_block, ts_sell, L, data, rtok, q_amt, col, HUB, ORACLE, ESC, W, S1, AGENT)

    anvil = subprocess.Popen(["anvil", "--fork-url", live, "--fork-block-number", str(fork_block), "--port", str(PORT),
                              "--silent", "--auto-impersonate"], env=E)
    try:
        for _ in range(60):
            try:
                rpc("eth_blockNumber", [])
                break
            except Exception:
                time.sleep(1)
        ts0 = int(rpc("eth_getBlockByNumber", ["latest", False])["timestamp"], 16)
        assert ts_sell - ts0 >= 12, f"not enough time before the sell ({ts_sell - ts0}s)"
        ts = iter(range(ts0 + 1, ts_sell))
        for who in (W, L):
            rpc("anvil_setBalance", [who, hex(10 ** 18)])
        price = int(call(ORACLE, "getPrice(address)(int256)", rtok).split()[0])
        coll = 2 * 10 ** 16  # 0.02 rToken (C's escrow cap is small)
        borrow = 1_000_000  # 1 USDC (P1 hourly limit is 10 USDC)
        fee = (borrow * 50 + 9999) // 10000
        set_storage(USDC, mapping_slot(W, USDC_BALANCE_SLOT), 100 * 10 ** 6)
        set_storage(USDC, mapping_slot(L, USDC_BALANCE_SLOT), 10 * 10 ** 6)
        set_storage(rtok, mapping_slot(W, RTOKEN_BALANCE_SLOT), coll * RTOKEN_SHARE_SCALE)
        l_before_tok = int(call(rtok, "balanceOf(address)(uint256)", L).split()[0])

        print("setup (W = C's dev wallet, S1 its sub-account)")
        send(W, USDC, cd("approve(address,uint256)", HUB, MAXU), next(ts), "W approves USDC to hub")
        send(W, HUB, cd("deposit(uint256,address)", 50 * 10 ** 6, W), next(ts), "hub.deposit 50 USDC")
        send(W, rtok, cd("approve(address,uint256)", ESC, MAXU), next(ts), "W approves rToken to escrow")
        send(W, ESC, cd("deposit(uint256,address)", coll, S1), next(ts), f"escrow.deposit {coll / 1e18} -> S1")
        items = [(EVC, "0x0000000000000000000000000000000000000000", cd("enableCollateral(address,address)", S1, ESC)),
                 (EVC, "0x0000000000000000000000000000000000000000", cd("enableController(address,address)", S1, HUB)),
                 (HUB, S1, cd("borrow(uint256,address)", borrow, W)),
                 (HUB, S1, cd("borrow(uint256,address)", fee, AGENT))]
        b = "[" + ",".join(f"({x},{y},0,{z})" for x, y, z in items) + "]"
        send(W, EVC, cd("batch((address,address,uint256,bytes)[])", b), next(ts), "S1 borrows 1 USDC + P1 fee")
        new_price = price * 3 // 10
        send(W, ORACLE, cd("adminSetPrice(address,uint128)", rtok, new_price), next(ts),
             f"oracle admin: price {price / 1e18:.2f} -> {new_price / 1e18:.2f}")
        liq = call(HUB, "checkLiquidation(address,address,address)(uint256,uint256)", L, S1, ESC).split("\n")
        print(f"  checkLiquidation: maxRepay {liq[0]} maxYield {liq[1]}")
        seized = int(liq[1].split()[0])
        # L starts with exactly quote - seized, so the sale needs the seized tokens (L ends with ~0).
        start = q_amt - seized
        topup = start - l_before_tok
        set_storage(rtok, mapping_slot(L, RTOKEN_BALANCE_SLOT), start * RTOKEN_SHARE_SCALE)
        code = subprocess.check_output(["forge", "inspect", "Batch7702", "deployedBytecode"], text=True,
                                       env=E).strip().splitlines()[-1]
        rpc("anvil_setCode", [L, code])
        # anvil has no Arbitrum precompiles; Reality's manager calls ArbSys.arbBlockNumber().
        stub = subprocess.check_output(["forge", "inspect", "ArbSysStub", "deployedBytecode"], text=True,
                                       env=E).strip().splitlines()[-1]
        rpc("anvil_setCode", ["0x0000000000000000000000000000000000000064", stub])
        print(f"  L = {L}: Batch7702 code set (EIP-7702 stand-in); rToken balance set to {start / 1e18} "
              f"(= quote {q_amt / 1e18} - seized {seized / 1e18:.6f}; it held {l_before_tok / 1e18})")

        # One transaction from L.
        Z = "0x0000000000000000000000000000000000000000"
        litems = [(EVC, Z, cd("enableController(address,address)", L, HUB)),
                  (EVC, Z, cd("enableCollateral(address,address)", L, ESC)),
                  (HUB, L, cd("liquidate(address,address,uint256,uint256)", S1, ESC, MAXU, 0)),
                  (HUB, L, cd("repay(uint256,address)", MAXU, L)),
                  (HUB, L, cd("disableController()")),
                  (ESC, L, cd("redeem(uint256,address,address)", MAXU, L, L))]
        lb = "[" + ",".join(f"({x},{y},0,{z})" for x, y, z in litems) + "]"
        targets = [USDC, EVC, rtok, ROUTER]
        datas = [cd("approve(address,uint256)", HUB, MAXU), cd("batch((address,address,uint256,bytes)[])", lb),
                 cd("approve(address,uint256)", ROUTER, MAXU), data]
        usdc_before = int(call(USDC, "balanceOf(address)(uint256)", L).split()[0])
        payout_before = int(call(USDC, "balanceOf(address)(uint256)", PAYOUT).split()[0])
        print("one transaction from L at the sell's original timestamp")
        rc = send(L, L, cd("exec(address[],bytes[])", "[" + ",".join(targets) + "]", "[" + ",".join(datas) + "]"),
                  ts_sell, "liquidate + repay + redeem + RFQ sell")
        usdc_after = int(call(USDC, "balanceOf(address)(uint256)", L).split()[0])
        payout_after = int(call(USDC, "balanceOf(address)(uint256)", PAYOUT).split()[0])
        tok_after = int(call(rtok, "balanceOf(address)(uint256)", L).split()[0])
        print(f"result: L USDC {usdc_before / 1e6} -> {usdc_after / 1e6} (+{(usdc_after - usdc_before) / 1e6}); "
              f"payout EOA -{(payout_before - payout_after) / 1e6}; L {col['symbol']} left {tok_after / 1e18}; "
              f"S1 debt {call(HUB, 'debtOf(address)(uint256)', S1)}; {len(rc['logs'])} logs")
        out = {"sell": a.sell, "fork_block": fork_block, "taker": L, "symbol": col["symbol"], "quote_amount": q_amt,
               "seized_estimate": seized, "topup": topup, "tx": rc["transactionHash"], "gas": int(rc["gasUsed"], 16),
               "usdc_received": usdc_after - usdc_before, "payout_paid": payout_before - payout_after}
        os.makedirs("docs/arbitrumTest/data/tenderly", exist_ok=True)
        json.dump(out, open("docs/arbitrumTest/data/tenderly/rfq-liquidation-fork.json", "w"), indent=1)
        print("wrote docs/arbitrumTest/data/tenderly/rfq-liquidation-fork.json")
        if a.keep:
            print(f"anvil left running on {RPC}; Ctrl-C to stop")
            anvil.wait()
    finally:
        if not a.keep:
            anvil.terminate()


if __name__ == "__main__":
    main()
