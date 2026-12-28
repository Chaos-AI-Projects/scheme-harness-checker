"""Token meter, spend ledger and spending stop for the HC-113 runs (HC-117).

Every lane appends one row per model call to one ledger file, so each lane
sees what the others have spent. Two limits read it. A cell is one driver
run, meaning one model in one arm. None starts once the ledger has reached
--start-stop, and no lane makes another call once it has reached
--hard-stop. A call already in flight finishes, so the total can pass the
hard stop by at most one call per lane.
"""

from __future__ import annotations

import fcntl
import json
import os
import time
import urllib.error

from paper_eval import tier_a

# The estimate for package A plus 15%, and its hard stop, in USD
# (plans/hc-113-experiment-plan.md in the overlord vault).
START_STOP = 39.10
HARD_STOP = 45.0

# USD per million tokens, input and output, from the same plan.
PRICES = {
    "claude-opus-5-5": (4, 20),
    "anthropic/claude-opus-5.5": (4, 20),
    "openai/gpt-6.2-sol": (2, 10),
    "minimax/minimax-m3": (0.30, 1.20),
    "deepseek/deepseek-v4-flash": (0.22, 0.66),
}

# Fewer than real text has, so an unmetered prompt is priced high.
CHARS_PER_TOKEN = 2


class SpendStop(SystemExit):
    """A limit was reached. Not an Exception, so no driver records it as one
    task's model error and carries on to the next task."""


class Ledger:
    def __init__(self, path: str):
        self.path = path

    def append(self, row: dict) -> None:
        with open(self.path, "a") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            f.write(json.dumps(row) + "\n")

    def total(self) -> float:
        """USD spent so far. A row it cannot read raises: the sum would be low."""
        if not os.path.exists(self.path):
            return 0.0
        with open(self.path) as f:
            fcntl.flock(f, fcntl.LOCK_SH)
            return sum(json.loads(line)["usd"] for line in f)

    def start_cell(self, start_stop: float) -> None:
        spent = self.total()
        if spent >= start_stop:
            raise SpendStop(f"no new cell: ${spent:.2f} spent, start stop ${start_stop:.2f}")


class Metered:
    """A model whose every call is priced into the ledger before it returns."""

    def __init__(self, inner, ledger: Ledger, cell: str, price: tuple[float, float],
                 hard_stop: float = HARD_STOP):
        self.inner = inner
        self.name = inner.name
        self.ledger = ledger
        self.cell = cell
        self.price = price
        self.hard_stop = hard_stop

    @property
    def last_usage(self):
        return self.inner.last_usage

    def __call__(self, messages: list[dict]) -> str:
        spent = self.ledger.total()
        if spent >= self.hard_stop:
            raise SpendStop(f"stopped: ${spent:.2f} spent, hard stop ${self.hard_stop:.2f}")
        try:
            reply = self.inner(messages)
        except Exception as exc:
            self._record(messages, exc)
            raise
        self._record(messages, None)
        return reply

    def _record(self, messages: list[dict], exc: Exception | None) -> None:
        usage = self.inner.last_usage
        estimated = False
        counts = [(usage or {}).get(k) for k in ("prompt_tokens", "completion_tokens")]
        if None not in counts:
            tin, tout = counts
        elif isinstance(exc, (tier_a.NotAnswered, urllib.error.URLError)):
            # The server answered with an error, or was never reached.
            tin = tout = 0
        else:
            # Sent, and perhaps billed: a timeout here or at the gateway, a
            # dropped connection, or a reply that carried no token counts.
            estimated = True
            tin = sum(len(m["content"]) for m in messages) // CHARS_PER_TOKEN
            tout = tier_a.NUM_CTX
        self.ledger.append({
            "at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            "model": self.name, "cell": self.cell,
            "tokens_in": tin, "tokens_out": tout,
            "usd": (tin * self.price[0] + tout * self.price[1]) / 1e6,
            "estimated": estimated,
            "error": None if exc is None else f"{type(exc).__name__}: {exc}",
        })


def add_model_args(p) -> None:
    """The options every driver uses to name a model, its route and its limits."""
    p.add_argument("--api", choices=["ollama", "openai"], default="ollama")
    p.add_argument("--endpoint", help="default http://127.0.0.1:11434 for ollama")
    p.add_argument("--key-file", help="API key for --api openai")
    p.add_argument("--no-temperature", action="store_true",
                   help="send no temperature field (--api openai only), for a model that refuses one")
    p.add_argument("--ledger", help="spend ledger shared by all lanes; --api openai needs one")
    p.add_argument("--cell", help="name of this run in the ledger; default the --out file name")
    p.add_argument("--price", type=float, nargs=2, metavar=("IN", "OUT"),
                   help="USD per million tokens, for a model spend.PRICES lacks")
    p.add_argument("--start-stop", type=float, default=START_STOP,
                   help="start nothing once the ledger holds this many USD")
    p.add_argument("--hard-stop", type=float, default=HARD_STOP,
                   help="make no further call once the ledger holds this many USD")


def model_from_args(p, args):
    """The model args names, metered when a ledger is given. May raise SpendStop."""
    if args.api == "openai":
        if not (args.endpoint and args.key_file):
            p.error("--api openai needs --endpoint and --key-file")
        if not args.ledger:
            p.error("--api openai needs --ledger")
        price = tuple(args.price) if args.price else PRICES.get(args.model)
        if price is None:
            p.error(f"no price for {args.model}: give --price IN OUT")
        with open(args.key_file) as f:
            key = f.read().strip()
        temperature = {"temperature": None} if args.no_temperature else {}
        model = tier_a.OpenAIModel(args.model, key, args.endpoint, **temperature)
    else:
        if args.no_temperature:
            p.error("--no-temperature needs --api openai")
        price = tuple(args.price) if args.price else (0, 0)
        model = tier_a.OllamaModel(args.model, args.endpoint or "http://127.0.0.1:11434")
    if not args.ledger:
        return model
    ledger = Ledger(args.ledger)
    ledger.start_cell(args.start_stop)
    return Metered(model, ledger, args.cell or os.path.basename(args.out), price,
                   hard_stop=args.hard_stop)
