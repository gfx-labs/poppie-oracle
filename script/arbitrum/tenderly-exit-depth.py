#!/usr/bin/env python3
"""Exit depth for listed Reality rTokens (POP-43, POP-70): what a liquidator gets for selling $X of collateral now.

Routes measured:
  pool  Uniswap v3 rToken/USDC pools (reality-pools.py found only rAAPL, rCRCL, rHOOD, rSPCX; v4 pools are spam).
        Each size is a Tenderly simulation of QuoterV2.quoteExactInputSingle at the latest block: USDC out and the
        loss against the oracle price.
  rfq   Reality's RFQ: per-trade max per session from the public API snapshot (reality-api-snapshot.py CSV). Pricing
        is Reality's quote, not measurable without an API quote.
Payout float: USDC balance history of Reality's RFQ payout EOA (Etherscan token transfers): current, minimum over the
window, largest 1 h net outflow, top-ups. The float bounds how many RFQ sells can clear before a top-up.

  script/arbitrum/tenderly-exit-depth.py [--sizes 1000,5000,12000,24000,48000,96000] [--csv OUT] [--days 30]
"""
import argparse, csv, datetime, importlib.util, json, os, sys, time, urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import tenderly as T  # noqa: E402

spec = importlib.util.spec_from_file_location("roa", os.path.join(HERE, "reality-open-actions.py"))
roa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(roa)

QUOTER = "0x61fFE014bA17989E743c5F6cB21bF9697530B21e"
USDC = "0xaf88d065e77c8cc2239327c5edb3a432268e5831"
PAYOUT = "0x0c4d7e3b3e85a27fb8d0397ff3be3041f706431e"
ORACLE_C = "0x9F9C71aDf39Fa22d588011e8f664A6Cefb7Cd3A2"


def quote_calldata(tok_in, tok_out, fee, amount):
    # quoteExactInputSingle((tokenIn, tokenOut, amountIn, fee, sqrtPriceLimitX96))
    return ("0xc6a5026a" + T.word(tok_in).hex() + T.word(tok_out).hex() + T.word(amount).hex() + T.word(fee).hex()
            + T.word(0).hex())


def payout_float(days):
    key = roa.env("ARBISCAN_API_KEY")
    rows, page = [], 1
    since = int(time.time()) - days * 86400
    while True:
        q = dict(chainid=42161, module="account", action="tokentx", contractaddress=USDC, address=PAYOUT, page=page,
                 offset=1000, sort="desc", apikey=key)
        r = roa.http_json("https://api.etherscan.io/v2/api?" + urllib.parse.urlencode(q))
        res = r.get("result")
        if not isinstance(res, list) or not res:
            break
        rows += res
        if len(res) < 1000 or int(res[-1]["timeStamp"]) < since or page >= 10:
            break
        page += 1
        time.sleep(0.3)
    rows = [x for x in rows if int(x["timeStamp"]) >= since]
    rows.sort(key=lambda x: (int(x["blockNumber"]), int(x.get("transactionIndex", 0)), int(x.get("logIndex", 0) or 0)))
    url = roa.rpc_url()
    now_bal = int(roa.batch_call(url, [(USDC, "0x70a08231" + T.word(PAYOUT).hex())])[0], 16)
    # walk back from the current balance
    deltas = [(int(x["timeStamp"]), (int(x["value"]) if x["to"].lower() == PAYOUT else -int(x["value"])),
               x["from"].lower(), x["to"].lower()) for x in rows]
    bal, hist = now_bal, []
    for ts, d, f, t in reversed(deltas):
        hist.append((ts, bal))
        bal -= d
    hist.reverse()
    inflows = [(ts, d, f) for ts, d, f, t in deltas if d > 0]
    big_in = [(ts, d, f) for ts, d, f in inflows if d >= 50_000 * 10 ** 6]
    out_1h, j, run = 0, 0, 0
    outs = [(ts, -d) for ts, d, f, t in deltas if d < 0]
    for i in range(len(outs)):
        run += outs[i][1]
        while outs[j][0] < outs[i][0] - 3600:
            run -= outs[j][1]
            j += 1
        out_1h = max(out_1h, run)
    return {"now": now_bal / 1e6, "min": min(b for _, b in hist) / 1e6 if hist else None,
            "min_at": datetime.datetime.utcfromtimestamp(min(hist, key=lambda x: x[1])[0]).isoformat() if hist else None,
            "transfers": len(rows), "max_1h_outflow": out_1h / 1e6, "topups_50k_plus": len(big_in),
            "topup_sources": sorted({f for _, _, f in big_in}), "days": days}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--sizes", default="1000,5000,12000,24000,48000,96000")
    ap.add_argument("--pools", default="docs/arbitrumTest/data/tenderly/pools-2026-12-11.json")
    ap.add_argument("--rfq", default="docs/issuerResearch/data/reality/rfq-limits-2026-12-10.csv")
    ap.add_argument("--csv")
    ap.add_argument("--days", type=int, default=30)
    a = ap.parse_args()
    sizes = [int(s) for s in a.sizes.split(",")]
    assets = {x["symbol"]: x["token"] for x in json.load(open("deployments/arbitrum-reality-assets.json"))["assets"]}
    pools = [p for p in json.load(open(a.pools))["pools"] if p["version"] == "v3" and p["quote"] == "USDC"]
    rfq = {r["symbol"]: r for r in csv.DictReader(open(a.rfq))}
    out = []
    for p in pools:
        tok = assets[p["symbol"]]
        price = int(T.simulate(T.tx("0x0000000000000000000000000000000000000001", ORACLE_C,
                                    "0x41976e09" + T.word(tok).hex()))["output"], 16) / 1e18
        sims = [T.tx("0x0000000000000000000000000000000000000001", QUOTER,
                     quote_calldata(tok, USDC, p["fee"], int(s / price * 1e18))) for s in sizes]
        for s, sim in zip(sizes, sims):
            r = T.simulate(sim)
            got = int(r["output"][2:66], 16) / 1e6 if r["ok"] else None
            row = {"symbol": p["symbol"], "route": f"v3 pool {p['pool']}", "size_usd": s, "oracle_price": price,
                   "usdc_out": got, "loss_pct": None if got is None else round(100 * (1 - got / s), 2),
                   "sim_ok": r["ok"]}
            out.append(row)
            print(f"{p['symbol']:<6} pool ${s:>7,}: " + (f"{got:>10,.0f} USDC  loss {row['loss_pct']}%" if got else f"revert {r['error']}"))
    for sym in sorted({p["symbol"] for p in pools}):
        r = rfq.get(sym, {})
        print(f"{sym:<6} RFQ per-trade max: regular {r.get('regularMarket_max_usd')} pre {r.get('preMarket_max_usd')} "
              f"after {r.get('afterMarket_max_usd')} overnight {r.get('overnightMarket_max_usd')} offHours {r.get('offHours_status')}")
    f = payout_float(a.days)
    print(f"RFQ payout EOA {PAYOUT}: now {f['now']:,.0f} USDC; min over {a.days} d {f['min']:,.0f} ({f['min_at']}); "
          f"largest 1 h outflow {f['max_1h_outflow']:,.0f}; top-ups >= $50k: {f['topups_50k_plus']} from {f['topup_sources']}")
    if a.csv:
        with open(a.csv, "w", newline="") as fh:
            w = csv.DictWriter(fh, fieldnames=list(out[0].keys()))
            w.writeheader()
            w.writerows(out)
        json.dump(f, open(a.csv.replace(".csv", "-payout.json"), "w"), indent=1)
        print("wrote", a.csv, file=sys.stderr)


if __name__ == "__main__":
    main()
