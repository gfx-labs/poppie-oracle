#!/usr/bin/env python3
"""CoW quotes for selling rTokens into USDC, against instance C's oracle price (POP-70 exit evidence).

Read-only: quotes only, nothing is signed or executed. CoW solvers route rToken sells to Reality's RFQ, so a
quote below the RFQ per-trade limit shows the exit a third-party liquidator gets with no onboarding.

  script/arbitrum/cow-quotes.py --limits docs/issuerResearch/data/reality/rfq-limits-<date>.csv [--names ..] [--json OUT]

Sizes per name: $1k, 90% and 98% of the regular-session RFQ per-trade limit, and 102% (one order past it).
Limits come from a reality-api-snapshot.py CSV, prices from C's oracle (getPrice, 18 decimals), via ALCHEMY_API_KEY
in .env or the public RPC.
"""
import argparse, csv, datetime, json, os, time, urllib.request

USDC = "0xaf88d065e77c8cC2239327C5EDb3A432268e5831"
COW = "https://api.cow.fi/arbitrum_one/api/v1/quote"
TAKER = "0x000000000000000000000000000000000000dEaD"  # any address; quotes are not bound to a signer
DEFAULT = "rAAPL,rNVDA,rTSLA,rHOOD,rMSTR,rCOST,rEBAY"


def env(key):
    if os.path.exists(".env"):
        for line in open(".env"):
            k, _, v = line.strip().rstrip("\r").partition("=")
            if k.strip() == key:
                return v.strip().strip('"')
    return None


def post(url, body):
    req = urllib.request.Request(url, json.dumps(body).encode(), {"Content-Type": "application/json", "User-Agent": "Mozilla/5.0"})
    try:
        return json.load(urllib.request.urlopen(req, timeout=60)), None
    except urllib.error.HTTPError as e:
        return None, e.read().decode()[:200]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--names", default=DEFAULT)
    ap.add_argument("--limits", required=True)
    ap.add_argument("--json")
    a = ap.parse_args()

    key = env("ALCHEMY_API_KEY")
    rpc = f"https://arb-mainnet.g.alchemy.com/v2/{key}" if key else "https://arb1.arbitrum.io/rpc"
    oracle = json.load(open("deployments/arbitrum-c.json"))["oracle"]["address"]
    tokens = {x["symbol"]: x["token"] for x in json.load(open("deployments/arbitrum-reality-assets.json"))["assets"]}
    limits = {r["symbol"]: float(r["regularMarket_max_usd"]) for r in csv.DictReader(open(a.limits)) if r["regularMarket_max_usd"]}

    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    print(f"CoW quotes, {now}, oracle {oracle}")
    out = []
    for sym in a.names.split(","):
        token = tokens[sym]
        res, err = post(rpc, {"jsonrpc": "2.0", "id": 1, "method": "eth_call",
                              "params": [{"to": oracle, "data": "0x41976e09" + token[2:].lower().rjust(64, "0")}, "latest"]})
        if err or "error" in res:
            print(f"  {sym}: oracle read failed {err or res['error']}")
            continue
        price = int(res["result"], 16) / 1e18
        lim = limits.get(sym)
        sizes = [1000] + ([lim * f for f in (0.9, 0.98, 1.02)] if lim else [])
        for usd in sizes:
            amount = int(usd / price * 1e18)
            q, err = post(COW, {"sellToken": token, "buyToken": USDC, "from": TAKER, "receiver": TAKER,
                                "kind": "sell", "sellAmountBeforeFee": str(amount), "priceQuality": "optimal",
                                "signingScheme": "eip712", "onchainOrder": False, "appData": "{}"})
            row = {"sym": sym, "usd": round(usd, 2), "limit": lim, "price": price, "out": None, "loss": None, "err": err}
            if q:
                got = int(q["quote"]["buyAmount"]) / 1e6
                row.update(out=got, loss=1 - got / usd)
            out.append(row)
            tag = f"{row['loss']:.2%}" if row["loss"] is not None else row["err"]
            print(f"  {sym:7} limit ${lim or 0:>6,.0f}  sell ${usd:>9,.0f}  -> {tag}")
            time.sleep(1)
    if a.json:
        json.dump({"at": now, "oracle": oracle, "quotes": out}, open(a.json, "w"), indent=1)
        print(f"wrote {a.json}")


if __name__ == "__main__":
    main()
