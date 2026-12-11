#!/usr/bin/env python3
"""Snapshot Reality's public Asset API: RFQ per-trade limits and ticker status (POP-43, POP-99, RE-19).

Read-only, no onboarding. Reality's API overview says the API needs an access key, but on 2026-12-10 these two
endpoints answered without one (the Market endpoints, schedule and sessions, did not):
  GET https://api.realityfinance.xyz/api/v1/rwa/assets/limits?type=RFQ   per name, per session: status, min/maxNotional (USD, per trade)
  GET https://api.realityfinance.xyz/api/v1/rwa/assets/tickers           per ticker: status active/inactive, tokens, multiplier
Reality (2026-12-10): the limits are per trade and apply in the off-hours and weekend sessions too ("offHours").

  script/arbitrum/reality-api-snapshot.py                 # summary for the listed names (deployments/arbitrum-reality-assets.json)
  script/arbitrum/reality-api-snapshot.py --csv OUT.csv   # also write one row per rToken on Arbitrum

Exit code 2 if a listed name's ticker is inactive (delisted or halted) or its RFQ is inactive in every session,
so a cron or the monitor can alert on it. The site geo-blocks some regions; run from an allowed one.
"""
import argparse, collections, csv, datetime, json, sys, urllib.request

API = "https://api.realityfinance.xyz/api/v1/rwa/assets"
SESSIONS = ["preMarket", "regularMarket", "afterMarket", "overnightMarket", "offHours"]
ASSETS = "deployments/arbitrum-reality-assets.json"


def get(path):
    req = urllib.request.Request(f"{API}/{path}", headers={"User-Agent": "Mozilla/5.0"})
    r = json.load(urllib.request.urlopen(req, timeout=60))
    if str(r.get("code")) != "200" or not isinstance(r.get("data"), list):
        sys.exit(f"{path}: unexpected response {str(r)[:300]}")
    return r["data"]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--csv", help="write one row per Arbitrum rToken here")
    a = ap.parse_args()
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M")
    limits = {x["symbol"]: x for x in get("limits?type=RFQ")}
    tickers = get("tickers")
    arb = {}
    for t in tickers:
        for tok in t.get("tokens", []):
            if tok.get("network") == "ARB":
                arb[tok["symbol"]] = {"ticker": t["ticker"], "status": t.get("status"), "type": t.get("type"),
                                      "address": tok["address"].lower(), "multiplier": tok.get("multiplier"),
                                      "value24h": t.get("tradeValueUsd24h")}
    listed = {x["symbol"]: x["token"].lower() for x in json.load(open(ASSETS))["assets"]}

    def sess(sym, s):
        v = limits.get(sym, {}).get(s) or {}
        return v.get("status"), v.get("maxNotional")

    rows = []
    for sym, t in sorted(arb.items()):
        r = {"symbol": sym, "ticker": t["ticker"], "address": t["address"], "ticker_status": t["status"],
             "type": t["type"], "multiplier": t["multiplier"], "listed": sym in listed, "value24h_usd": t["value24h"]}
        for s in SESSIONS:
            r[f"{s}_status"], r[f"{s}_max_usd"] = sess(sym, s)
        rows.append(r)
    if a.csv:
        with open(a.csv, "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0]))
            w.writeheader()
            w.writerows(rows)
        print(f"wrote {a.csv} ({len(rows)} rTokens)", file=sys.stderr)

    print(f"Reality public API, read {now} UTC: {len(limits)} RFQ limit rows, {len(tickers)} tickers "
          f"({sum(1 for t in tickers if t.get('status') != 'active')} not active)")
    for s in SESSIONS:
        c = collections.Counter(sess(sym, s) for sym in limits)
        print(f"  all names, {s:<15} " + ", ".join(f"{st}/{'$%dk' % (mx // 1000) if mx else '-'}: {n}"
                                                    for (st, mx), n in c.most_common(6)))
    lr = [r for r in rows if r["listed"]]
    print(f"\nlisted names ({len(listed)}; {len(lr)} found in the API):")
    tiers = collections.Counter(r["regularMarket_max_usd"] for r in lr)
    print("  regular-session per-trade max: " + ", ".join(f"${(k or 0) // 1000}k: {n}" for k, n in sorted(tiers.items(), key=lambda x: -(x[0] or 0))))
    bad = []
    for sym, addr in sorted(listed.items()):
        r = next((x for x in lr if x["symbol"] == sym), None)
        if r is None:
            bad.append(f"{sym}: not in the API")
            continue
        if r["address"] != addr:
            bad.append(f"{sym}: API address {r['address']} != listed {addr}")
        if r["ticker_status"] != "active":
            bad.append(f"{sym}: ticker status {r['ticker_status']} (delisted or halted?)")
        if all(r[f"{s}_status"] in (None, "inactive") for s in SESSIONS):
            bad.append(f"{sym}: RFQ inactive in every session")
    for sym in sorted(listed):
        r = next((x for x in lr if x["symbol"] == sym), None)
        if r:
            print(f"  {sym:<9} " + " ".join(f"{s[:3]}={r[f'{s}_status'] or '-'}/{(r[f'{s}_max_usd'] or 0) // 1000}k" for s in SESSIONS))
    if bad:
        print("\nALERT:\n  " + "\n  ".join(bad))
        sys.exit(2)
    print("\nno alerts")


if __name__ == "__main__":
    main()
