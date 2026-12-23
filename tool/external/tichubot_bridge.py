"""Bridge between the app's headless runner and a yDiffraction/TichuBot model.

``ExternalAi`` (lib/headless/external_ai.dart) has the protocol. Run with the
TichuBot checkout as the working directory and its own Python, which
``tool/external/setup.sh`` prepares:

  build/external/TichuBot/.venv/bin/python tool/external/tichubot_bridge.py --model ppo_r4_2800

The bridge keeps the round in TichuBot's engine, fed with the app's deals and
every action the app applied, and drives it as TichuBot's own arena does
(``tichubot.eval.simulate.play_round``): the Grand Tichu on the first eight
cards with nobody's calls shown, the exchange decided before any of it is
applied, a Tichu offered before each of the seat's turns until it plays its
first card, the Dragon given to the left opponent. Seats and directions match
the app's: play passes to seat + 1, which is "left".

TichuBot is installed only in its own environment, so it is loaded at run
time and typed here by the parts the bridge uses (``Table``, ``Agent``).
"""

from __future__ import annotations

import argparse
import contextlib
import importlib
import json
import sys
from collections.abc import Callable
from typing import Protocol, TextIO, cast

SEATS = 4
NORMAL_CARDS = 52
LOWEST_RANK = 2
MAX_SETTLE_STEPS = 64

# TichuBot's card names (tichubot/game/cards.py).
SUIT_LETTERS = ("G", "S", "B", "R")  # the app's black, green, red, blue
RANKS = ("2", "3", "4", "5", "6", "7", "8", "9", "10", "B", "D", "K", "A")  # ORDER2
SPECIALS = ("Ma", "Hu", "Ph", "Dr")  # wire numbers 52..55
CARD_ORDER = (*SPECIALS, *(s + r for s in SUIT_LETTERS for r in RANKS))
ORDER = ("0", "Ma", *RANKS, "Dr")  # rank index: Ma = 1, 2..A = 2..14, Dr = 15

Answer = dict[str, object]


class Table(Protocol):
    """``tichubot.game.engine.Tichu``: one round."""

    turn: int
    trick: list[list[str]]
    trick_owner: int
    finish: list[int]
    cards: list[list[str]]
    grand_tichu_calls: list[int]
    tichu_calls: list[int]
    played_by: list[list[str]]
    wish: str

    def next_player(self, *, dog: bool, player: int) -> None:
        """Move the turn on from ``player``."""

    def player_pass(self, player: int, dragon: int | None = None) -> None:
        """``player`` passes (or collects the trick)."""

    def play(self, player: int, play: list[str], wish: str = "") -> None:
        """``player`` plays the cards ``play``."""

    def call_tichu(self, player: int) -> None:
        """``player`` calls Tichu."""

    def schupfen(self, schupfs: list[list[str]]) -> None:
        """Apply the exchange: each seat's cards to left, partner, right."""


class Action(Protocol):
    """``tichubot.actions.canonical.CanonicalAction``."""

    cards: tuple[int, ...]
    combo_type: int
    mahjong_wish: int


class Agent(Protocol):
    """``tichubot.eval.simulate.Agent``: a model's four heads."""

    play: Callable[[Table, int], Action]
    schupf: Callable[[Table, int], list[str]]
    tichu: Callable[[Table, int], bool]
    grand: Callable[[Table, int], bool]


PreRoundTichu = Callable[[list[list[str]], list[int], list[int]], Table]


class BridgeError(Exception):
    """A request this bridge cannot carry out; answered with ``error``."""


def card_name(index: int) -> str:
    """Name the card the app numbers ``index`` as TichuBot does."""
    if index >= NORMAL_CARDS:
        return SPECIALS[index - NORMAL_CARDS]
    suit, rank = divmod(index, 13)
    return SUIT_LETTERS[suit] + RANKS[rank]


def card_index(name: str) -> int:
    """Give the app's number of the TichuBot card ``name``."""
    if name in SPECIALS:
        return NORMAL_CARDS + SPECIALS.index(name)
    return SUIT_LETTERS.index(name[0]) * 13 + RANKS.index(name[1:])


def field_int(req: dict[str, object], key: str) -> int:
    """Read the integer ``req[key]``."""
    value = req.get(key)
    if not isinstance(value, int):
        msg = f"{key} must be an integer in {req}"
        raise BridgeError(msg)
    return value


def field_cards(value: object) -> list[str]:
    """Read a list of card numbers as TichuBot card names."""
    if not isinstance(value, list) or not all(isinstance(i, int) for i in value):
        msg = f"not a list of cards: {value}"
        raise BridgeError(msg)
    return [card_name(cast("int", i)) for i in value]


def parse_request(line: str) -> dict[str, object]:
    """Read one request line."""
    req = json.loads(line)
    if not isinstance(req, dict):
        msg = f"not a request: {line}"
        raise BridgeError(msg)
    return cast("dict[str, object]", req)


def load(model: str) -> tuple[Agent, PreRoundTichu]:
    """Load ``model`` with its own schupf, Tichu and Grand Tichu heads, and TichuBot's table builder."""
    # One thread: the runner shards over the cores, one bridge per shard.
    importlib.import_module("torch").set_num_threads(1)
    tournament = importlib.import_module("tichubot.scripts.tournament")
    preprocess = importlib.import_module("tichubot.data.preprocess")
    agent, _, _ = tournament.build_agent(model, "cpu")
    return cast("Agent", agent), cast("PreRoundTichu", preprocess.pre_round_tichu)


class Bridge:
    """One table's round in TichuBot's engine, and the model's decisions there."""

    def __init__(self, agent: Agent, pre_round_tichu: PreRoundTichu) -> None:
        """Play with ``agent``; ``pre_round_tichu`` builds TichuBot's tables."""
        self.agent = agent
        self.pre_round_tichu = pre_round_tichu
        self.hands: list[list[str]] = [[] for _ in range(SEATS)]
        self.grand = [0] * SEATS
        self.early_tichu = [0] * SEATS
        self.schupfs: dict[int, list[str]] = {}
        self.t: Table | None = None
        self.pending_dragon: int | None = None

    def handle(self, req: dict[str, object]) -> Answer:
        """Apply one event or answer one decision."""
        op = req.get("op")
        if op == "round":
            hands = req.get("hands")
            if not isinstance(hands, list) or len(hands) != SEATS:
                msg = "round needs four hands"
                raise BridgeError(msg)
            self.start_round([field_cards(hand) for hand in hands])
            return {}
        seat = field_int(req, "seat")
        if op == "decide":
            if req.get("kind") == "play" and "trick" in req:
                self.check_mirror(seat, req)
            return self.decide(str(req.get("kind")), seat)
        self.event(str(op), seat, req)
        return {}

    def start_round(self, hands: list[list[str]]) -> None:
        """Forget the last round; ``hands`` are the new deal, the first eight cards first."""
        self.hands = hands
        self.grand = [0] * SEATS
        self.early_tichu = [0] * SEATS
        self.schupfs = {}
        self.t = None
        self.pending_dragon = None

    def event(self, op: str, seat: int, req: dict[str, object]) -> None:
        """Apply the app's action ``op`` by ``seat``."""
        match op:
            case "grand":
                self.grand[seat] = int(req.get("call") is True)
            case "tichu":
                if self.t is None:
                    self.early_tichu[seat] = 1
                else:
                    self.t.call_tichu(seat)
            case "schupf":
                self.schupfs[seat] = [card_name(field_int(req, k)) for k in ("left", "partner", "right")]
                if len(self.schupfs) == SEATS:
                    self.start_play()
            case "play":
                wish = req.get("wish")
                self.play(seat, field_cards(req.get("cards")), wish if isinstance(wish, int) else None)
            case "pass":
                self.expect_turn(seat).player_pass(seat, self.pending_dragon)
            case "dragon":
                # The app's choice; TichuBot's engine awards it when it collects the trick.
                self.pending_dragon = field_int(req, "to")
                self.settle()
            case _:
                msg = f"unknown op {op!r}"
                raise BridgeError(msg)

    def table(self) -> Table:
        """Return the round in play (after the exchange)."""
        if self.t is None:
            msg = "no round in play yet"
            raise BridgeError(msg)
        return self.t

    def start_play(self) -> None:
        """Apply the exchange and hand the lead to the Mah Jong (as ``play_round`` does)."""
        t = self.pre_round_tichu(self.hands, self.grand, self.early_tichu)
        t.schupfen([self.schupfs[s] for s in range(SEATS)])
        t.turn = next(p for p in range(SEATS) if "Ma" in t.cards[p])
        t.trick_owner = 0
        self.t = t

    def settle(self) -> None:
        """Skip seats that are out and let a trick's owner collect it, as ``play_round`` does."""
        t = self.table()
        for _ in range(MAX_SETTLE_STEPS):
            player = t.turn
            if t.finish[player]:
                t.next_player(dog=False, player=player)
            elif t.trick and player == t.trick_owner:
                t.player_pass(player, self.pending_dragon)
                if not t.trick:
                    self.pending_dragon = None
            else:
                return
        msg = "the table does not settle"
        raise BridgeError(msg)

    def expect_turn(self, seat: int) -> Table:
        """Return the table, after checking it is ``seat``'s turn there too."""
        self.settle()
        t = self.table()
        if t.turn != seat:
            msg = f"seat {seat} acts, but TichuBot's engine has seat {t.turn} to act"
            raise BridgeError(msg)
        return t

    def play(self, seat: int, move: list[str], wish: int | None) -> None:
        """Apply the app's play of ``move`` (with its Mah Jong ``wish``)."""
        t = self.expect_turn(seat)
        if not set(move) <= set(t.cards[seat]):
            msg = f"seat {seat} does not hold {move}"
            raise BridgeError(msg)
        t.play(seat, move, ORDER[wish] if wish is not None else "")
        if wish is not None:
            # The app's rule: a wish stands even when the Mah Jong's own play
            # holds that rank (TichuBot's engine clears it at once).
            t.wish = ORDER[wish]
        # play_round's rule; the app's own choice replaces it when it comes.
        self.pending_dragon = (seat + 1) % SEATS if move == ["Dr"] else None

    def check_mirror(self, seat: int, req: dict[str, object]) -> None:
        """Check TichuBot's trick and wish against the app's (``req``) before ``seat`` plays."""
        t = self.expect_turn(seat)
        ours = sorted(card_index(c) for c in t.trick[-1]) if t.trick else []
        theirs = sorted(card_index(c) for c in field_cards(req.get("trick")))
        if theirs == [card_index("Hu")]:
            theirs = []  # the Dog leaves the lead open
        wish = req.get("wish")
        app_wish = ORDER[wish] if isinstance(wish, int) else ""
        if ours != theirs or t.wish != app_wish:
            msg = (
                f"mirror diverged before seat {seat} plays: app trick {theirs} wish {app_wish!r}, "
                f"TichuBot trick {ours} wish {t.wish!r} (owner {t.trick_owner}, finished {t.finish}, "
                f"hand sizes {[len(h) for h in t.cards]})"
            )
            raise BridgeError(msg)

    def decide(self, kind: str, seat: int) -> Answer:
        """Return the model's decision of ``kind`` for ``seat``."""
        match kind:
            case "grand":
                view = self.pre_round_tichu([h[:8] for h in self.hands], [0] * SEATS, [0] * SEATS)
                return {"call": bool(self.agent.grand(view, seat))}
            case "schupf":
                view = self.pre_round_tichu(self.hands, self.grand, self.early_tichu)
                left, partner, right = self.agent.schupf(view, seat)
                return {"left": card_index(left), "partner": card_index(partner), "right": card_index(right)}
            case "tichu":
                t = self.expect_turn(seat)
                allowed = not t.grand_tichu_calls[seat] and not t.tichu_calls[seat] and not t.played_by[seat]
                return {"call": bool(allowed and self.agent.tichu(t, seat))}
            case "play":
                action = self.agent.play(self.expect_turn(seat), seat)
                if action.combo_type == 0:
                    return {"pass": True}
                cards = [CARD_ORDER[i] for i in action.cards]
                wish = action.mahjong_wish
                # Rank index 1 is the Mah Jong itself: no wish. A wish for a
                # rank this play holds is met at once in TichuBot's engine, so
                # it means no wish; the app would keep it open.
                if "Ma" not in cards or wish < LOWEST_RANK or ORDER[wish] in {c[1:] for c in cards}:
                    wish = None
                return {"cards": [card_index(c) for c in cards], "wish": wish}
            case "dragon":
                return {"to": (seat + 1) % SEATS}
            case _:
                msg = f"unknown decision {kind!r}"
                raise BridgeError(msg)


def serve(handle: Callable[[dict[str, object]], Answer], answers: TextIO) -> None:
    """Answer each request line of stdin with ``handle`` until stdin closes."""
    for line in sys.stdin:
        if not line.strip():
            continue
        try:
            answer = handle(parse_request(line))
        # The other engine refusing one of our moves (a card it does not
        # hold, a play it cannot read) abandons the game, as a refusal of
        # the bridge's own does.
        except (BridgeError, ValueError, KeyError, IndexError) as e:
            answer = {"error": f"{type(e).__name__}: {e}"}
        answers.write(json.dumps(answer) + "\n")
        answers.flush()


def main() -> None:
    """Answer the runner's requests, one JSON line each, until stdin closes."""
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--model", default="ppo_r4_2800", help="a TichuBot entrant (default: its strongest model)")
    args = parser.parse_args()
    answers = sys.stdout
    # stdout carries the answers only: anything TichuBot prints goes to stderr.
    with contextlib.redirect_stdout(sys.stderr):
        serve(Bridge(*load(args.model)).handle, answers)


if __name__ == "__main__":
    main()
