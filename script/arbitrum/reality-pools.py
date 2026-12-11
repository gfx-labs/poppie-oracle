#!/usr/bin/env python3
"""List every Uniswap v3 and v4 pool that holds a listed Reality rToken on Arbitrum, with live state (POP-70, POP-43).

Read-only: Etherscan v2 logs (ARBISCAN_API_KEY) and eth_call (ARBITRUM_RPC_URL / ALCHEMY_API_KEY). No Tenderly.

  script/arbitrum/reality-pools.py [--json OUT]

v4: PoolManager Initialize logs with the rToken as currency0 or currency1; state from StateView (slot0, liquidity).
v3: factory getPool(rToken, quote, fee) for USDC, USDT0 and WETH at every fee tier.
Depth for a given trade size is measured separately (tenderly-exit-depth.py).
"""
import argparse, importlib.util, json, os, sys, time, urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("roa", os.path.join(HERE, "reality-open-actions.py"))
roa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(roa)

POOL_MANAGER = "0x360e68faccca8ca495c1b759fd9eee466db9fb32"
STATE_VIEW = "0x76fd297e2d437cd7f76d50f01afe6160f86e9990"
V3_FACTORY = "0x1F98431c8aD98523631AE4a59f267346ea31F984"
T_INIT = "0xdd466e674ea557f56295e2d0218a125ea4b4f0f6f3307b95f85e6110838d6438"
QUOTES = {"USDC": "0xaf88d065e77c8cc2239327c5edb3a432268e5831", "USDT0": "0xfd086bc7cd5c481dcc9c85ebe478a1c0b69fcbb9",
          "WETH": "0x82af49447d8a07e3bd95bd0d56f35241523fbab1", "ETH": "0x0000000000000000000000000000000000000000"}
NAMES = {v: k for k, v in QUOTES.items()}
V3_FEES = (100, 500, 3000, 10000)


def pad(a):
    return "0x" + "0" * 24 + a[2:].lower()


def v4_pools(key, token):
    out = []
    for pos in ("topic1", "topic2"):
        q = {"chainid": 42161, "module": "logs", "action": "getLogs", "address": POOL_MANAGER, "topic0": T_INIT,
             pos: pad(token), "topic0_" + pos[-1] + "_opr": "and", "fromBlock": 0, "toBlock": "latest",
             "page": 1, "offset": 1000, "apikey": key}
        for attempt in range(5):
            r = roa.http_json("https://api.etherscan.io/v2/api?" + urllib.parse.urlencode(q))
            res = r.get("result")
            if isinstance(res, list):
                break
            if "No records" in str(r.get("message")):
                res = []
                break
            time.sleep(1)
        for l in res or []:
            d = l["data"][2:]
            hooks = "0x" + d[64 * 3 + 24: 64 * 4]
            fee = int(d[0:64], 16)
            ts = int(d[64:128], 16)
            ts = ts - (1 << 256) if ts >= 1 << 255 else ts
            out.append({"version": "v4", "id": l["topics"][1], "currency0": "0x" + l["topics"][2][-40:],
                        "currency1": "0x" + l["topics"][3][-40:], "fee": fee, "tickSpacing": ts, "hooks": hooks,
                        "created_block": int(l["blockNumber"], 16)})
        time.sleep(0.25)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--json")
    a = ap.parse_args()
    key = roa.env("ARBISCAN_API_KEY")
    url = roa.rpc_url()
    assets = json.load(open("deployments/arbitrum-reality-assets.json"))["assets"]
    pools = []
    for x in assets:
        tok = x["token"].lower()
        for p in v4_pools(key, tok):
            p["symbol"] = x["symbol"]
            p["quote"] = NAMES.get(p["currency1"] if p["currency0"] == tok else p["currency0"], "other")
            pools.append(p)
    # v3: factory getPool for each token x quote x fee
    calls, meta = [], []
    for x in assets:
        for qn, qa in QUOTES.items():
            if qn == "ETH":
                continue
            for fee in V3_FEES:
                data = "0x1698ee82" + pad(x["token"])[2:] + pad(qa)[2:] + hex(fee)[2:].rjust(64, "0")
                calls.append((V3_FACTORY, data))
                meta.append((x, qn, fee))
    for (x, qn, fee), r in zip(meta, roa.batch_call(url, calls)):
        addr = "0x" + r[-40:] if r and len(r) >= 42 else None
        if addr and int(addr, 16):
            pools.append({"version": "v3", "symbol": x["symbol"], "quote": qn, "fee": fee, "pool": addr})
    # state
    st_calls = []
    for p in pools:
        if p["version"] == "v4":
            st_calls += [(STATE_VIEW, "0xc815641c" + p["id"][2:]), (STATE_VIEW, "0xfa6793d5" + p["id"][2:])]
        else:
            st_calls += [(p["pool"], "0x3850c7bd"), (p["pool"], "0x1a686502")]
    res = roa.batch_call(url, st_calls)
    for i, p in enumerate(pools):
        s0, liq = res[2 * i], res[2 * i + 1]
        p["sqrtPriceX96"] = int(s0[2:66], 16) if s0 and len(s0) >= 66 else None
        p["liquidity"] = int(liq, 16) if liq and liq != "0x" else None
    pools.sort(key=lambda p: (p["symbol"], p["version"], -(p["liquidity"] or 0)))
    live = [p for p in pools if p.get("liquidity")]
    print(f"{len(pools)} pools on {len({p['symbol'] for p in pools})} of {len(assets)} listed rTokens; "
          f"{len(live)} with in-range liquidity")
    for p in pools:
        extra = f"hooks {p['hooks']}" if p["version"] == "v4" and int(p["hooks"], 16) else ""
        ident = p.get("id", p.get("pool"))
        print(f"{p['symbol']:<8} {p['version']} {p['quote']:<6} fee {p['fee']:>6} L={p['liquidity'] or 0:<14} "
              f"{ident} {extra}")
    if a.json:
        json.dump({"read_at": roa.iso(int(time.time())), "pools": pools}, open(a.json, "w"), indent=1)
        print("wrote", a.json, file=sys.stderr)


if __name__ == "__main__":
    main()
