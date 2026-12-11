#!/usr/bin/env python3
"""Repeated-trade check on Reality's RFQ (RE-21, POP-43).

Reality says its RFQ is hedge-based and absorbs repeated trades ("10 in a row",
"millions within 1-2 s"). This reads the fills recorded by the Tenderly analysis
and reports how closely RFQ sells actually follow each other on Arbitrum.

A burst is a run of sells (any name) where each gap to the previous sell is at
most W seconds. Amounts are in tokens; the fills file has no USD values, so the
USD side comes from the payout-float file (largest one-hour outflow).

Usage: script/arbitrum/reality-rfq-bursts.py [fills.json] [payout.json]
"""
import collections, datetime, json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "..", "..", "docs", "arbitrumTest", "data", "tenderly")
fills_path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(DATA, "rfq-fills-2026-12-11.json")
payout_path = sys.argv[2] if len(sys.argv) > 2 else os.path.join(DATA, "exit-depth-2026-12-11-payout.json")


def utc(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%d %H:%M:%S")


d = json.load(open(fills_path))
sells = sorted((f for f in d["fills"] if f["side"] == "sell"), key=lambda f: (f["block"], f["time"]))
print(f"fills read {d['read_at']}: {len(d['fills'])} fills, {len(sells)} sells")

per_block = collections.Counter(f["block"] for f in sells)
print(f"most sells in one block: {per_block.most_common(1)[0][1]}")

for w in (2, 10, 60):
    bursts, cur = [], [sells[0]]
    for f in sells[1:]:
        if f["time"] - cur[-1]["time"] <= w:
            cur.append(f)
        else:
            bursts.append(cur)
            cur = [f]
    bursts.append(cur)
    top = max(bursts, key=len)
    names = dict(collections.Counter(f["symbol"] for f in top))
    print(f"gaps <= {w:>2}s: longest run {len(top)} sells over {top[-1]['time'] - top[0]['time']}s "
          f"from {utc(top[0]['time'])} UTC {names}; runs of 10+: {sum(len(b) >= 10 for b in bursts)}")

if os.path.exists(payout_path):
    p = json.load(open(payout_path))
    print(f"payout EOA: now {p['now']:,.0f} USDC, {p['days']}-day low {p['min']:,.0f} ({p['min_at']}), "
          f"largest 1h outflow {p['max_1h_outflow']:,.0f}, top-ups >= $50k: {p['topups_50k_plus']}")
