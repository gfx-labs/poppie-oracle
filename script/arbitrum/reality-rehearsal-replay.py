#!/usr/bin/env python3
"""Reality split rehearsal, step 2: replay the recorded setup onto a Tenderly VNet.

The VNet must be forked from Arbitrum at the same FORK_BLOCK as the recording, so every sender
nonce (and so every created address) matches. Native balances go through tenderly_setBalance; each
transaction is one unsigned eth_sendTransaction (the VNet admin RPC accepts any sender). Receipts
are checked once at the end.

    reality-rehearsal-replay.py VNET_ADMIN_RPC RUN_DIR
"""
import json
import sys
import urllib.request

rpc_url, run = sys.argv[1], sys.argv[2]


def rpc(method, params):
    req = urllib.request.Request(rpc_url, json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode(),
                                 {"content-type": "application/json"})
    r = json.load(urllib.request.urlopen(req))
    if "error" in r:
        raise SystemExit(f"{method}: {r['error']}")
    return r["result"]


stack = dict(l.strip().split("=", 1) for l in open(f"{run}/stack.env") if "=" in l)
head = int(rpc("eth_blockNumber", []), 16)
print("vnet head", head, "fork block", stack["FORK_BLOCK"])
fund = [l.strip() for l in open(f"{run}/fund.txt") if l.strip()]
rpc("tenderly_setBalance", [fund, "0x56BC75E2D63100000"])
hashes = []
for line in open(f"{run}/txs.jsonl"):
    t = json.loads(line)
    tx = {"from": t["from"], "data": t["input"], "value": t["value"], "gas": t["gas"]}
    if t["to"]:
        tx["to"] = t["to"]
    hashes.append(rpc("eth_sendTransaction", [tx]))
bad = []
for i, h in enumerate(hashes):
    r = rpc("eth_getTransactionReceipt", [h])
    if r is None or r["status"] != "0x1":
        bad.append((i, h))
print(len(hashes), "txs sent;", "all succeeded" if not bad else f"FAILED: {bad}")
with open(f"{run}/replay-hashes.txt", "w") as f:
    f.write("\n".join(hashes) + "\n")
sys.exit(1 if bad else 0)
