#!/usr/bin/env python3
"""Tenderly REST helpers for on-chain analysis (POP-70, 43, 78, 14, 18, 98; docs/arbitrumTest/TenderlyAnalysis.md).

Simulations and bundles only: no VNets here (the Nodes allowance is full; stateful work runs on local anvil forks).
Credentials, from the environment or .env (all required): TENDERLY_ACCESS_KEY, TENDERLY_ACCOUNT, TENDERLY_PROJECT.
Nothing here signs or broadcasts.

    from tenderly import simulate, bundle, erc20_balance_override, safe_threshold_override
"""
import json, os, time, urllib.error, urllib.request

ARB = "42161"


def env(name, default=""):
    if os.environ.get(name):
        return os.environ[name]
    for path in (".env", os.path.join(os.path.dirname(__file__), "..", "..", ".env")):
        try:
            for line in open(path):
                if line.startswith(name + "="):
                    return line.split("=", 1)[1].strip().strip("\"'")
        except FileNotFoundError:
            pass
    return default


ACCOUNT = env("TENDERLY_ACCOUNT")
PROJECT = env("TENDERLY_PROJECT")
BASE = f"https://api.tenderly.co/api/v1/account/{ACCOUNT}/project/{PROJECT}"


class TenderlyError(RuntimeError):
    pass


def _post(path, body):
    key = env("TENDERLY_ACCESS_KEY")
    for name, v in (("TENDERLY_ACCESS_KEY", key), ("TENDERLY_ACCOUNT", ACCOUNT), ("TENDERLY_PROJECT", PROJECT)):
        if not v:
            raise TenderlyError(f"{name} missing (environment or .env)")
    req = urllib.request.Request(BASE + path, json.dumps(body).encode(),
                                 {"X-Access-Key": key, "content-type": "application/json"})
    for attempt in range(4):
        try:
            return json.load(urllib.request.urlopen(req, timeout=120))
        except urllib.error.HTTPError as e:
            msg = e.read().decode(errors="replace")[:400]
            if e.code == 429 and attempt < 3:
                time.sleep(2 * (attempt + 1))
                continue
            # Stop on auth/quota problems: these need a human (see POP-107 notes).
            raise TenderlyError(f"HTTP {e.code} on {path}: {msg}")


def tx(frm, to, data="0x", value=0, gas=8_000_000, overrides=None, timestamp=None):
    """One simulation request (Arbitrum). overrides: {addr: {"storage": {slot: val}, "balance": wei, "code": hex}}.
    timestamp: block timestamp override for this step (bundle steps at a fixed block share one timestamp otherwise,
    which trips time-based guards such as EVK's liquidation cool-off)."""
    t = {"network_id": ARB, "from": frm, "to": to, "input": data, "value": str(value), "gas": gas,
         "gas_price": "0", "save": False, "save_if_fails": False, "simulation_type": "full"}
    if timestamp is not None:
        t["block_header"] = {"timestamp": hex(timestamp)}
    if overrides:
        # Keys MUST be EIP-55 checksummed: Tenderly carries bundle state under checksummed addresses, and an override
        # keyed in another casing is kept as a separate entry and re-applied on later bundle steps, so reads after a
        # write can return the override value (seen 2026-12-11, sims cee059f0 / 7c766fbe).
        t["state_objects"] = {checksum(a): {k: (str(v) if k == "balance" else v) for k, v in o.items()}
                              for a, o in overrides.items()}
    return t


def _result(r):
    t = r["transaction"]
    info = t.get("transaction_info") or {}
    ct = info.get("call_trace") or {}
    return {"ok": t["status"], "block": t["block_number"], "gas": t.get("gas_used"),
            "output": ct.get("output"), "error": t.get("error_message") or ct.get("error"),
            "error_data": ct.get("error_reason") or ct.get("output") if not t["status"] else None,
            "logs": info.get("logs") or [], "id": (r.get("simulation") or {}).get("id"), "raw": r}


def simulate(t, block=None, save=False):
    body = dict(t, save=save, save_if_fails=save)
    if block is not None:
        body["block_number"] = block
    return _result(_post("/simulate", body))


def bundle(txs, block=None, save=False):
    """Simulate txs in order; each sees the previous one's state. Overrides on the first apply to all."""
    sims = []
    for i, t in enumerate(txs):
        s = dict(t, save=save, save_if_fails=save)
        if block is not None:
            s["block_number"] = block
        sims.append(s)
    r = _post("/simulate-bundle", {"simulations": sims})
    return [_result(x) for x in r["simulation_results"]]


# ---- storage-slot helpers ------------------------------------------------------------------------------------------

def _keccak(b):
    from Crypto.Hash import keccak  # pycryptodome
    k = keccak.new(digest_bits=256)
    k.update(b)
    return k.digest()


def keccak_hex(b):
    try:
        return "0x" + _keccak(b).hex()
    except ImportError:
        import subprocess
        return subprocess.check_output(["cast", "keccak", "0x" + b.hex()], text=True,
                                       env=dict(os.environ, FOUNDRY_DISABLE_NIGHTLY_WARNING="1")).strip()


def checksum(addr):
    """EIP-55 checksum address."""
    a = addr.lower().replace("0x", "")
    h = keccak_hex(a.encode())[2:]
    return "0x" + "".join(c.upper() if c.isalpha() and int(h[i], 16) >= 8 else c for i, c in enumerate(a))


def word(x):
    if isinstance(x, str):
        x = int(x, 16)
    return x.to_bytes(32, "big")


def mapping_slot(key_addr, base_slot):
    """Slot of mapping(address => ...)[key] at base slot (Solidity layout)."""
    return keccak_hex(word(key_addr) + word(base_slot))


# Known balance-mapping base slots (found with find_balance_slot, recorded here).
USDC_BALANCE_SLOT = 9  # Arbitrum native USDC (FiatTokenV2_2)
# RWAToken (verified source, RWATokenRebaseUpgradeable): ERC-7201 RebaseStorage at 0x75d8…2400 =
# {_name, _symbol, _rawBalances, _totalRaw, _rebaseIndex, _allowances}; _rawBalances is location + 2.
RTOKEN_BALANCE_SLOT = 0x75d8384af452ea12cc31bf93b07215d6c5e2ed3ac4b69fcfe5a3ee47532a2400 + 2


RTOKEN_SHARE_SCALE = 10 ** 18  # RWAToken stores _rawBalances = balanceOf * 1e18 (SHARE_SCALE)


def erc20_balance_override(token, holder, amount, base_slot):
    return {token: {"storage": {mapping_slot(holder, base_slot): "0x" + word(amount).hex()}}}


def rtoken_balance_override(token, holder, amount_wei):
    """amount_wei: balanceOf units (18 dp). Note: totalSupply is not adjusted."""
    return erc20_balance_override(token, holder, amount_wei * RTOKEN_SHARE_SCALE, RTOKEN_BALANCE_SLOT)


def rtoken_allowance_override(token, owner, spender, amount):
    """RebaseStorage._allowances (location + 5): mapping(owner => mapping(spender => uint256)), plain units."""
    inner = int(mapping_slot(owner, RTOKEN_BALANCE_SLOT + 3), 16)
    return {token: {"storage": {mapping_slot(spender, inner): "0x" + word(amount).hex()}}}


def usdc_balance_override(holder, amount6):
    return erc20_balance_override("0xaf88d065e77c8cC2239327C5EDb3A432268e5831", holder, amount6, USDC_BALANCE_SLOT)


def safe_threshold_override(safe, threshold=1):
    """Safe v1.3/1.4: threshold at slot 4. With threshold 1 an owner can execTransaction with a v=1 'approved hash'
    signature (r = owner address, s = 0) when the owner is msg.sender."""
    return {safe: {"storage": {"0x" + word(4).hex(): "0x" + word(threshold).hex()}}}


def safe_prevalidated_sig(owner):
    return "0x" + word(owner).hex() + word(0).hex() + "01"


def merge(*overrides):
    out = {}
    for o in overrides:
        for a, v in o.items():
            a = a.lower()
            cur = out.setdefault(a, {})
            for k, x in v.items():
                if k == "storage":
                    cur.setdefault("storage", {}).update(x)
                else:
                    cur[k] = x
    return out


if __name__ == "__main__":
    r = simulate(tx("0x0000000000000000000000000000000000000001", "0xad52f70d93a373b5211841d10a620b8bc0982395",
                    "0x4ad09aa5"))
    print("rEA isDelisted:", r["ok"], r["output"], "block", r["block"])
