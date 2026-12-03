#!/usr/bin/env python3
"""Seed prices for instance C (POP-101), read live from Chainlink Data Streams v8 feeds.

Reads deployments/arbitrum-c-assets.json and the Streams dev keys from ../oracleSystem/.env
(STREAMS_USER_ID, STREAMS_SECRET, CANDLESTICK_API_KEY; values are never printed).
For each ticker it fetches the latest v8 report (midPrice, 18 dp) and cross-checks it against
the Candlestick API's latest 1-minute close: a mismatch above --tolerance means the feed ID is
mapped to the wrong ticker, and the script exits non-zero.

Writes {"<ticker>": "<price18>", ...} (stock prices, before any multiplier) to --out.
The deploy script applies the multiplier on-chain (wrapper convertToAssets / rToken uiMultiplier).
"""
import argparse, hashlib, hmac, json, os, sys, time, urllib.parse, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
UA = {"User-Agent": "poppie-seed/0.1", "Accept": "application/json"}


def load_env(path):
    env = {}
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if "=" in line and not line.startswith("#"):
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip().strip('"').strip("'")
    return env


def streams_latest(user, secret, feed):
    path = "/api/v1/reports/latest?feedID=" + feed
    ts = str(int(time.time() * 1000))
    body_hash = hashlib.sha256(b"").hexdigest()
    msg = f"GET {path} {body_hash} {user} {ts}"
    sig = hmac.new(secret.encode(), msg.encode(), hashlib.sha256).hexdigest()
    h = dict(UA, **{"Authorization": user, "X-Authorization-Timestamp": ts, "X-Authorization-Signature-SHA256": sig})
    r = json.loads(urllib.request.urlopen(urllib.request.Request("https://api.dataengine.chain.link" + path, headers=h), timeout=20).read())
    rep = r["report"]
    data = bytes.fromhex(rep["fullReport"][2:])
    off = int.from_bytes(data[96:128], "big")
    n = int.from_bytes(data[off:off + 32], "big")
    blob = data[off + 32:off + 32 + n]
    if len(blob) < 288 or not feed.startswith("0x0008"):
        raise ValueError(f"{feed}: not a v8 report")
    mid = int.from_bytes(blob[224:256], "big")
    status = int.from_bytes(blob[256:288], "big")
    return mid, status, int(rep["observationsTimestamp"])


def candle_token(user, key):
    data = urllib.parse.urlencode({"login": user, "password": key}).encode()
    req = urllib.request.Request("https://priceapi.dataengine.chain.link/api/v1/authorize", data=data,
                                 headers=dict(UA, **{"Content-Type": "application/x-www-form-urlencoded"}))
    return json.loads(urllib.request.urlopen(req, timeout=20).read())["d"]["access_token"]


def candle_last(tok, ticker):
    now = int(time.time())
    q = urllib.parse.urlencode({"symbol": ticker + "USD", "resolution": "5m", "from": now - 4 * 86400, "to": now})
    req = urllib.request.Request("https://priceapi.dataengine.chain.link/api/v1/history?" + q,
                                 headers=dict(UA, Authorization="Bearer " + tok))
    r = json.loads(urllib.request.urlopen(req, timeout=30).read())
    if not r.get("c"):
        return None, None
    i = max(range(len(r["t"])), key=lambda j: r["t"][j])
    return r["c"][i], r["t"][i]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--assets", default=os.path.join(ROOT, "deployments/arbitrum-c-assets.json"))
    ap.add_argument("--env", default=os.path.join(ROOT, "../oracleSystem/.env"))
    ap.add_argument("--out", required=True)
    ap.add_argument("--tolerance", type=float, default=0.02)
    a = ap.parse_args()
    env = load_env(a.env)
    user, secret, ckey = env["STREAMS_USER_ID"], env["STREAMS_SECRET"], env["CANDLESTICK_API_KEY"]
    feeds = {}
    for x in json.load(open(a.assets))["assets"]:
        feeds.setdefault(x["ticker"], x["feedV8"])
    tok = candle_token(user, ckey)
    out, bad = {}, []
    for t, f in feeds.items():
        mid, status, obs = streams_latest(user, secret, f)
        c, ct = candle_last(tok, t)
        dev = abs(mid - c) / c if c else float("nan")
        ok = c is not None and dev <= a.tolerance
        print(f"{t:6} streams ${mid / 1e18:>10.4f} status={status} age={int(time.time()) - obs:>6}s   "
              f"candle ${(c or 0) / 1e18:>10.4f} age={int(time.time()) - (ct or 0):>7}s  dev={dev:.4%}  {'ok' if ok else 'MISMATCH'}")
        if not ok:
            bad.append(t)
        out[t] = str(mid)
    json.dump(out, open(a.out, "w"), indent=1)
    if bad:
        sys.exit(f"feed/ticker mismatch: {bad}")


if __name__ == "__main__":
    main()
