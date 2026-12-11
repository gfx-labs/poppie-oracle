#!/usr/bin/env python3
"""Sweep Reality's action registry for open actions: created, never executed, never cancelled (POP-99, RE-14, RE-19).

Reality (2026-12-10): a bug in their cancellation flow voided actions on their side without sending the cancel to
the registry, so such actions can still be executed by the admin Safe. rBITI 0x928e...893c and rHON 0x3710...18c6 are
the two they named. This lists every action in that state, with what executing it now would do.

Read-only. Reads registry logs through the Etherscan v2 API (ARBISCAN_API_KEY in .env) and token state through
ARBITRUM_RPC_URL, or Alchemy (ALCHEMY_API_KEY), or the public RPC.

  script/arbitrum/reality-open-actions.py                     # table to stdout
  script/arbitrum/reality-open-actions.py --json OUT.json     # also write the full record
  script/arbitrum/reality-open-actions.py --all-kinds         # include open Distribution and Name Change actions

Flags per open action:
  LISTED   the token is in deployments/arbitrum-reality-assets.json (Poppie lists it)
  SUPPLY   the token has holders (totalSupply > 0)
  PAST     the effective time has passed
  DUP      an executed Rebase on the same token has the same ratio (executing this one applies the step twice)
  EXPIRED  past the registry's execution window (date + afterDuration); rebase() reverts ActionNotInExecutionWindow
  DELISTED the token's isDelisted() is true

"Open" is decided on-chain: getActionStatus(id) == Valid (0), not executed or cancelled in the logs. Logs and chain
disagreeing is printed as a warning (RE-20).

Event layouts (RE-20, 2026-12-10): the token implementation is verified on Arbiscan (RWAToken, src/interfaces/
ICorporateActionOracle.sol); the registry itself is still unverified. ActionUpdated(bytes32 indexed id, address indexed
token, bytes32 ticker, uint256 date, bytes32 category, string report, uint8 actionType, uint8 status, bytes payload)
is emitted on creation and on every updateAction(); the latest one per id is the action's current state.
"""
import argparse, datetime, json, os, sys, time, urllib.parse, urllib.request

REGISTRY = "0xd01f8AA971A3f4d13d52299bDD30225B1D7F40F1"
T_UPDATED = "0x47f9e26c91a2cc80890dfdc5f40e1c4107c018f4bb7714957e6667af2ac01b32"  # ActionUpdated (create and update)
T_EXECUTED = "0x591982a42277a644d20517748e4d15b93fc9dae32684391ac214efe113ebf56b"  # ActionExecuted
T_CANCELLED = "0xe14001e6dc073dcec454ff94a41c0948803bb0696b542ee2890934fc9180417c"  # ActionCanceled(bytes32 indexed)
T_EXPIRATION = "0x0a4412876b8dc706bffee949706fae9dc41d9dedd16615b77894b94ede68fa93"  # ExpirationDurationUpdated(before, after)
KINDS = {0: "Rebase", 1: "Name Change", 2: "Distribution"}
STATUS = {0: "Valid", 1: "Invalid", 2: "Executed"}
ASSETS = "deployments/arbitrum-reality-assets.json"
SEL_SYMBOL, SEL_SUPPLY, SEL_MULT = "0x95d89b41", "0x18160ddd", "0xa60bf13d"  # symbol(), totalSupply(), uiMultiplier()
SEL_DELISTED = "0x4ad09aa5"  # isDelisted()
SEL_STATUS = "0xbea0897c"  # registry getActionStatus(bytes32)


def env(name):
    if os.environ.get(name):
        return os.environ[name]
    try:
        for line in open(".env"):
            if line.startswith(name + "="):
                return line.split("=", 1)[1].strip().strip("\"'")
    except FileNotFoundError:
        pass
    return ""


def http_json(url, body=None):
    for attempt in range(8):
        try:
            req = urllib.request.Request(url, data=json.dumps(body).encode() if body else None,
                                         headers={"Content-Type": "application/json", "User-Agent": "poppie"})
            return json.load(urllib.request.urlopen(req, timeout=60))
        except Exception as e:
            if attempt == 7:
                raise
            # Alchemy's free tier answers bursts with HTTP 429: back off exponentially.
            time.sleep(min(30, 2 ** attempt) if getattr(e, "code", None) == 429 else 1 + attempt)


def logs(key, topic0):
    """All registry logs with topic0, via Etherscan v2 (1,000 per call; continue from the last block, dedupe)."""
    out, seen, frm = [], set(), 0
    while True:
        q = urllib.parse.urlencode({"chainid": 42161, "module": "logs", "action": "getLogs", "address": REGISTRY,
                                    "topic0": topic0, "fromBlock": frm, "toBlock": "latest", "page": 1,
                                    "offset": 1000, "apikey": key})
        r = http_json("https://api.etherscan.io/v2/api?" + q)
        res = r.get("result")
        if not isinstance(res, list):
            if "No records" in str(r.get("message")):
                break
            if "rate limit" in str(res).lower():
                time.sleep(1)
                continue
            sys.exit(f"etherscan: {r}")
        new = [l for l in res if (l["transactionHash"], l["logIndex"]) not in seen]
        for l in new:
            seen.add((l["transactionHash"], l["logIndex"]))
        out += new
        if len(res) < 1000:
            break
        frm = int(res[-1]["blockNumber"], 16)
        time.sleep(0.25)
    return out


def word(data, i):
    return int(data[2 + 64 * i: 2 + 64 * (i + 1)], 16)


def dyn(data, head):
    off = word(data, head) // 32
    n = word(data, off)
    return bytes.fromhex(data[2 + 64 * (off + 1): 2 + 64 * (off + 1) + 2 * n])


def decode(l):
    d = l["data"]
    # (ticker, date, category, report, actionType, status, payload); "type" is the report string.
    a = {"id": l["topics"][1], "token": "0x" + l["topics"][2][-40:], "effective": word(d, 1),
         "type": dyn(d, 3).decode(errors="replace"), "kind": word(d, 4), "status": word(d, 5),
         "block": int(l["blockNumber"], 16), "log_index": int(l["logIndex"], 16) if l["logIndex"] not in ("0x", "") else 0,
         "tx": l["transactionHash"], "time": int(l["timeStamp"], 16)}
    body = dyn(d, 6)
    if a["kind"] == 0 and len(body) == 64:
        a["from_bps"], a["to_bps"] = int.from_bytes(body[:32], "big"), int.from_bytes(body[32:], "big")
    elif a["kind"] == 2 and len(body) >= 96:
        a["pay_token"] = "0x" + body[32 + 12:64].hex()
        a["per_token"] = int.from_bytes(body[64:96], "big") / 1e18
    return a


def rpc_url():
    if env("ARBITRUM_RPC_URL"):
        return env("ARBITRUM_RPC_URL")
    if env("ALCHEMY_API_KEY"):
        return "https://arb-mainnet.g.alchemy.com/v2/" + env("ALCHEMY_API_KEY")
    return "https://arb1.arbitrum.io/rpc"


def batch_call(url, calls):
    """eth_call batch; calls = [(to, data)]. Returns results in order (None on error)."""
    reqs = [{"jsonrpc": "2.0", "id": i, "method": "eth_call", "params": [{"to": to, "data": data}, "latest"]}
            for i, (to, data) in enumerate(calls)]
    res = {}
    for i in range(0, len(reqs), 25):  # small batches: Alchemy's free tier rejects large ones (HTTP 429)
        for r in http_json(url, reqs[i:i + 25]):
            res[r["id"]] = r.get("result")
        time.sleep(0.2)
    return [res.get(i) for i in range(len(reqs))]


def token_state(url, tokens):
    sels = (SEL_SYMBOL, SEL_SUPPLY, SEL_MULT, SEL_DELISTED)
    res = batch_call(url, [(t, s) for t in tokens for s in sels])
    out = {}
    for n, t in enumerate(tokens):
        sym, sup, mul, dl = res[len(sels) * n: len(sels) * (n + 1)]
        try:
            sym = dyn(sym, 0).decode(errors="replace") if sym and len(sym) > 130 else "?"
        except Exception:
            sym = "?"
        out[t] = {"symbol": sym, "supply": int(sup, 16) / 1e18 if sup and sup != "0x" else None,
                  "multiplier": int(mul, 16) / 1e18 if mul and mul != "0x" else None,
                  "delisted": bool(int(dl, 16)) if dl and dl != "0x" else None}
    return out


def action_status(url, ids):
    """Registry getActionStatus(id) for each id: 0 Valid, 1 Invalid, 2 Executed; None if the call fails."""
    res = batch_call(url, [(REGISTRY, SEL_STATUS + i[2:]) for i in ids])
    return {i: (int(r, 16) if r and r != "0x" else None) for i, r in zip(ids, res)}


def iso(ts):
    return datetime.datetime.fromtimestamp(ts, datetime.timezone.utc).strftime("%Y-%m-%d %H:%M")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--json", help="write the full record here")
    ap.add_argument("--all-kinds", action="store_true", help="include open Distribution and Name Change actions")
    a = ap.parse_args()
    key = env("ARBISCAN_API_KEY") or env("ETHERSCAN_API_KEY")
    if not key:
        sys.exit("needs ARBISCAN_API_KEY (an Etherscan v2 key) in the environment or .env")

    updates = sorted((decode(l) for l in logs(key, T_UPDATED)), key=lambda u: (u["block"], u["log_index"]))
    executed = {decode(l)["id"]: decode(l) for l in logs(key, T_EXECUTED)}
    cancelled = {l["topics"][1]: int(l["blockNumber"], 16) for l in logs(key, T_CANCELLED)}
    exp = logs(key, T_EXPIRATION)
    # Execution window [date - before, date + after]; 1 d / 120 d since block 474,385,827 (RE-20).
    before, after = (word(exp[-1]["data"], 0), word(exp[-1]["data"], 1)) if exp else (None, None)
    by_id, n_updates = {}, {}
    for u in updates:
        if u["id"] in by_id:  # updateAction(): keep the creation time, take the latest fields
            u = dict(u, created_time=by_id[u["id"]]["created_time"], created_block=by_id[u["id"]]["created_block"])
        else:
            u = dict(u, created_time=u["time"], created_block=u["block"])
        by_id[u["id"]] = u
        n_updates[u["id"]] = n_updates.get(u["id"], 0) + 1
    from_logs = [c for c in by_id.values()
                 if c["id"] not in executed and c["id"] not in cancelled and c["status"] == 0
                 and (a.all_kinds or c["kind"] == 0)]
    url = rpc_url()
    status = action_status(url, [c["id"] for c in from_logs])
    open_ = []
    for c in from_logs:
        s = status.get(c["id"])
        if s != 0:
            print(f"warning: {c['id']} looks open in the logs but getActionStatus = {STATUS.get(s, s)}",
                  file=sys.stderr)
            continue
        c["updates"] = n_updates[c["id"]]
        open_.append(c)
    if not a.all_kinds:
        open_ = [c for c in open_ if c["kind"] == 0]

    listed = {x["token"].lower(): x["symbol"] for x in json.load(open(ASSETS))["assets"]}
    state = token_state(url, sorted({c["token"] for c in open_}))
    executed_rebases = {}
    for e in executed.values():
        if e["kind"] == 0:
            executed_rebases.setdefault(e["token"], []).append(e)
    now = int(time.time())
    for c in open_:
        s = state.get(c["token"], {})
        c.update(symbol=s.get("symbol"), supply=s.get("supply"), multiplier=s.get("multiplier"))
        flags = []
        if c["token"].lower() in listed:
            flags.append("LISTED")
        if s.get("supply"):
            flags.append("SUPPLY")
        if c["effective"] <= now:
            flags.append("PAST")
        if after is not None:
            c["window"] = [c["effective"] - before, c["effective"] + after]
            if now > c["effective"] + after:
                flags.append("EXPIRED")
        if s.get("delisted"):
            flags.append("DELISTED")
        if c["updates"] > 1:
            flags.append("UPDATED")
        if c["kind"] == 0:
            same = [e for e in executed_rebases.get(c["token"], [])
                    if e.get("from_bps") == c.get("from_bps") and e.get("to_bps") == c.get("to_bps")]
            if same:
                flags.append("DUP")
                c["duplicate_of"] = [e["id"] for e in same]
            if s.get("multiplier") is not None and c.get("from_bps"):
                c["multiplier_if_executed"] = s["multiplier"] * c["to_bps"] / c["from_bps"]
        c["flags"] = flags
    open_.sort(key=lambda c: (not c["flags"].count("LISTED"), not c["flags"].count("SUPPLY"), c["effective"]))

    live = [c for c in open_ if "EXPIRED" not in c["flags"]]
    print(f"registry {REGISTRY}: {len(by_id)} actions created, {len(executed)} executed, {len(cancelled)} cancelled; "
          f"{len(open_)} open{'' if a.all_kinds else ' Rebase'}, {len(live)} still executable (read {iso(now)} UTC)")
    if after is not None:
        print(f"execution window: {before / 3600:g} h before to {after / 86400:g} d after the action date")
    print(f"{'symbol':<10} {'type':<13} {'ratio':>13} {'effective':<17} {'created':<17} {'supply':>12} "
          f"{'mult':>8} {'if exec':>8}  flags  id")
    for c in open_:
        ratio = f"{c['from_bps']}->{c['to_bps']}" if "from_bps" in c else (
            f"{c.get('per_token', 0):.4g}/tok" if "per_token" in c else "")
        sup = f"{c['supply']:.4f}" if c.get("supply") is not None else "?"
        mul = f"{c['multiplier']:.4g}" if c.get("multiplier") is not None else "?"
        ife = f"{c['multiplier_if_executed']:.4g}" if "multiplier_if_executed" in c else ""
        print(f"{c['symbol'] or '?':<10} {c['type']:<13} {ratio:>13} {iso(c['effective']):<17} {iso(c['created_time']):<17} "
              f"{sup:>12} {mul:>8} {ife:>8}  {','.join(c['flags']) or '-':<6} {c['id']}")
    if a.json:
        json.dump({"registry": REGISTRY, "read_at": iso(now), "created": len(by_id), "executed": len(executed),
                   "cancelled": len(cancelled), "execution_window_s": [before, after], "executable": len(live),
                   "open": open_}, open(a.json, "w"), indent=1)
        print(f"wrote {a.json}", file=sys.stderr)


if __name__ == "__main__":
    main()
