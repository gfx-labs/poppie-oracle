#!/usr/bin/env python3
"""Classify Reality RFQ fills on Arbitrum by route and sender type (POP-70, POP-43).

A fill moves rToken into Reality's RFQ executor (sell: rToken -> executor -> manager burn -> USDC from the payout EOA)
or out of it (buy: manager mint -> executor -> buyer). For each fill this reads the transaction's sender and target and
classifies the route: direct to the RFQ router, an EIP-7702 wallet calling itself (Reality's app), CoW settlement,
1inch, 0x, UniswapX, or other. Also writes the payout EOA's USDC flow (min balance, top-ups).

Read-only: Etherscan v2 logs (ARBISCAN_API_KEY) and eth_getTransactionByHash / eth_getCode (ALCHEMY_API_KEY).

  script/arbitrum/reality-rfq-sells.py [--names rNVDA,rAAPL,...] [--json OUT]
"""
import argparse, collections, datetime, importlib.util, json, os, sys, time, urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("roa", os.path.join(HERE, "reality-open-actions.py"))
roa = importlib.util.module_from_spec(spec)
spec.loader.exec_module(roa)

EXECUTOR = "0x6c530d192248b757c24884300e37d455c004319a"
ROUTER = "0xbc1d9760bd6ca468ca9fb5ff2cfbeac35d86c973"
MANAGER = "0x835b6725e6f017803d68a0ab78fdaaa6495c60bc"
PAYOUT = "0x0c4d7e3b3e85a27fb8d0397ff3be3041f706431e"
USDC = "0xaf88d065e77c8cc2239327c5edb3a432268e5831"
T_TRANSFER = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef"
ROUTES = {"0x9008d19f58aabd9ed0d60971565aa8510560ab41": "CoW", "0x111111125421ca6dc452d289314280a0f8842a65": "1inch",
          "0x0000000000001ff3684f28c67538d4d072c22734": "0x", "0x1bd1aadc9e230626c44a139d7e70d842749351eb": "UniswapX",
          "0xb274d5f4b833b61b340b654d600a864fb604a87c": "UniswapX", ROUTER: "RFQ router (direct)"}
DEFAULT = "rAAPL,rNVDA,rTSLA,rSPY,rQQQ,rCRCL,rHOOD,rMSTR,rGOOGL,rCOIN,rSPCX,rAMZN,rMETA,rMSFT,rMU,rSNDK,rPLTR,rAMD"


def logs(key, address, topics):
    out, frm = [], 0
    while True:
        q = dict(chainid=42161, module="logs", action="getLogs", address=address, topic0=T_TRANSFER, fromBlock=frm,
                 toBlock="latest", page=1, offset=1000, apikey=key, **topics)
        r = roa.http_json("https://api.etherscan.io/v2/api?" + urllib.parse.urlencode(q))
        res = r.get("result")
        if not isinstance(res, list):
            if "No records" in str(r.get("message")):
                break
            time.sleep(1)
            continue
        out += res
        if len(res) < 1000:
            break
        frm = int(res[-1]["blockNumber"], 16)
        time.sleep(0.25)
    seen, uniq = set(), []
    for l in out:
        k = (l["transactionHash"], l["logIndex"])
        if k not in seen:
            seen.add(k)
            uniq.append(l)
    return uniq


def pad(a):
    return "0x" + "0" * 24 + a[2:].lower()


def rpc_batch(url, reqs):
    out = {}
    for i in range(0, len(reqs), 20):
        chunk = [dict(r, jsonrpc="2.0", id=i + j) for j, r in enumerate(reqs[i:i + 20])]
        for r in roa.http_json(url, chunk):
            out[r["id"]] = r.get("result")
        time.sleep(0.25)
    return [out.get(i) for i in range(len(reqs))]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--names", default=DEFAULT)
    ap.add_argument("--json")
    a = ap.parse_args()
    key, url = roa.env("ARBISCAN_API_KEY"), roa.rpc_url()
    assets = {x["symbol"]: x["token"].lower() for x in json.load(open("deployments/arbitrum-reality-assets.json"))["assets"]}
    fills = []
    for n in a.names.split(","):
        tok = assets[n]
        ins = logs(key, tok, {"topic2": pad(EXECUTOR), "topic0_2_opr": "and"})   # rToken -> executor
        outs = logs(key, tok, {"topic1": pad(EXECUTOR), "topic0_1_opr": "and"})  # executor -> someone
        burn_txs = {l["transactionHash"] for l in outs if "0x" + l["topics"][2][-40:] == MANAGER}
        for l in ins:
            frm = "0x" + l["topics"][1][-40:]
            if frm == MANAGER:
                continue
            if l["transactionHash"] in burn_txs:
                fills.append({"side": "sell", "symbol": n, "tx": l["transactionHash"], "seller": frm,
                              "amount": int(l["data"], 16) / 1e18, "time": int(l["timeStamp"], 16),
                              "block": int(l["blockNumber"], 16)})
        mint_txs = {l["transactionHash"] for l in ins if "0x" + l["topics"][1][-40:] == MANAGER}
        for l in outs:
            to = "0x" + l["topics"][2][-40:]
            if l["transactionHash"] in mint_txs and to != MANAGER:
                fills.append({"side": "buy", "symbol": n, "tx": l["transactionHash"], "buyer": to,
                              "amount": int(l["data"], 16) / 1e18, "time": int(l["timeStamp"], 16),
                              "block": int(l["blockNumber"], 16)})
        print(f"{n}: {sum(f['symbol'] == n and f['side'] == 'sell' for f in fills)} sells, "
              f"{sum(f['symbol'] == n and f['side'] == 'buy' for f in fills)} buys", file=sys.stderr)
    txs = sorted({f["tx"] for f in fills})
    res = rpc_batch(url, [{"method": "eth_getTransactionByHash", "params": [h]} for h in txs])
    txinfo = {h: r for h, r in zip(txs, res) if r}
    senders = sorted({r["from"].lower() for r in txinfo.values()})
    codes = rpc_batch(url, [{"method": "eth_getCode", "params": [s, "latest"]} for s in senders])
    kind = {s: ("eoa" if c in (None, "0x") else "7702" if c.startswith("0xef0100") else "contract")
            for s, c in zip(senders, codes)}
    for f in fills:
        t = txinfo.get(f["tx"])
        if not t:
            f["route"] = "?"
            continue
        frm, to = t["from"].lower(), (t["to"] or "").lower()
        f["tx_from"], f["tx_to"], f["sender_kind"] = frm, to, kind.get(frm)
        f["route"] = ROUTES.get(to) or ("7702 wallet (self-call)" if to == frm else "other: " + to)
    by = collections.Counter((f["side"], f["route"].split(":")[0], f.get("sender_kind")) for f in fills)
    print("side  route                      sender     fills")
    for (side, route, sk), n in sorted(by.items(), key=lambda x: -x[1]):
        print(f"{side:<5} {route:<26} {sk or '?':<9} {n}")
    other = collections.Counter(f["route"] for f in fills if f["route"].startswith("other"))
    print("other targets:", other.most_common(8))
    sells = [f for f in fills if f["side"] == "sell"]
    third = [f for f in sells if f["route"] not in ("RFQ router (direct)", "7702 wallet (self-call)")]
    print(f"sells via a third-party venue (not the RFQ router or a self-calling 7702 wallet): {len(third)}")
    for f in sorted(third, key=lambda f: -f["amount"])[:10]:
        print("  ", datetime.datetime.utcfromtimestamp(f["time"]), f["symbol"], round(f["amount"], 4), f["route"], f["tx"])
    if a.json:
        json.dump({"read_at": roa.iso(int(time.time())), "fills": fills}, open(a.json, "w"), indent=1)
        print("wrote", a.json, file=sys.stderr)


if __name__ == "__main__":
    main()
