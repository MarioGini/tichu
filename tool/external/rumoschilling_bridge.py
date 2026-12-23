"""Bridge between the app's headless runner and rumoschilling/tichubot.

``ExternalAi`` (lib/headless/external_ai.dart) has the protocol; run it as
``tichubot_bridge.py``, with this bot's own Python, which
``tool/external/setup.sh`` prepares.

The bridge keeps the round in the bot's engine and asks its nets as its own
table does (``training/play.py``: every choice sampled from the net, seeded by
the deal here). The bot names a Tichu call and its play in one action, so the
play is chosen when the app offers the call and kept for the question that
follows. Cards, seats and directions are numbered as in the app.
"""

from __future__ import annotations

import argparse
import contextlib
import copy
import importlib
import sys
from typing import Any, cast

from tichubot_bridge import SEATS, Answer, BridgeError, field_int, serve

MAH_JONG = 52
DOG = 53

# One of the bot's actions: its cards, whether it calls Tichu, and whether an
# ambiguous Phoenix takes the higher reading.
Move = tuple[list[int], bool, bool]


class StackedDeck:
    """Stands in for the bot's random numbers, so that it deals the app's hands."""

    def __init__(self, hands: list[list[int]]) -> None:
        """Deal ``hands``, the first eight cards of each first."""
        self.order = [card for hand in hands for card in hand]

    def shuffle(self, cards: list[int]) -> None:
        """Put ``cards`` in the order of the deal."""
        cards[:] = self.order


class Bot:
    """The bot's nets and engine, which only its own environment has."""

    def __init__(self, model: str) -> None:
        """Load the checkpoint ``model``."""
        self.torch = importlib.import_module("torch")
        # One thread: the runner shards over the cores, one bridge per shard.
        self.torch.set_num_threads(1)
        self.cpu = self.torch.device("cpu")
        self.ask = importlib.import_module("training.play")
        self.readings = importlib.import_module("tichu_env.combinations").binary_phoenix_interpretations
        self.table_type = importlib.import_module("tichu_env.game_state").GameState
        self.net, self.pass_net, self.grand_net, self.kind, _ = self.ask.load_play_bundle(model, None, self.cpu)
        if self.pass_net is None or self.grand_net is None:
            msg = f"{model} lacks the net for the exchange or the Grand Tichu"
            raise BridgeError(msg)


class Bridge:
    """One table's round in the bot's engine, and the bot's decisions there."""

    def __init__(self, bot: Bot) -> None:
        """Play with ``bot``."""
        self.bot = bot
        self.t: Any = None
        self.grand = [False] * SEATS
        self.schupfs: dict[int, tuple[int, int, int]] = {}
        self.chosen: tuple[tuple[int, int], Move] | None = None

    def handle(self, req: dict[str, object]) -> Answer:
        """Apply one event or answer one decision."""
        op = req.get("op")
        if op == "round":
            hands = req.get("hands")
            if not isinstance(hands, list) or len(hands) != SEATS:
                msg = "round needs four hands"
                raise BridgeError(msg)
            self.start_round([card_list(hand) for hand in hands])
            return {}
        seat = field_int(req, "seat")
        if op == "decide":
            if req.get("kind") == "play":
                self.check_mirror(seat, req)
            return self.decide(str(req.get("kind")), seat)
        self.event(str(op), seat, req)
        return {}

    def start_round(self, hands: list[list[int]]) -> None:
        """Deal ``hands``, the first eight cards of each first."""
        self.bot.torch.manual_seed(hash(tuple(map(tuple, hands))) & 0xFFFFFFFF)
        self.t = self.bot.table_type(track_history=True, rng=StackedDeck(hands))
        self.t.player_model_ids = [0, 1, 0, 1]  # partners share a net, opponents do not
        self.t.reset(with_calling=True, with_passing=True)
        self.grand = [False] * SEATS
        self.schupfs = {}
        self.chosen = None

    def event(self, op: str, seat: int, req: dict[str, object]) -> None:
        """Apply the app's action ``op`` by ``seat``."""
        t = self.t
        match op:
            case "grand":
                self.grand[seat] = req.get("call") is True
            case "tichu":
                t.tichu_declarations[seat] = 1
            case "schupf":
                self.schupfs[seat] = (field_int(req, "left"), field_int(req, "partner"), field_int(req, "right"))
                if len(self.schupfs) == SEATS:
                    self.exchange()
            case "play":
                cards = card_list(req.get("cards"))
                # The app always reads an ambiguous Phoenix higher.
                accept(ok=t.play(seat, (cards, False, True)), what=f"play {cards} by seat {seat}")
                if MAH_JONG in cards:
                    t.set_mahjong_wish(req.get("wish"))
            case "pass":
                accept(ok=t.play(seat, []), what=f"pass by seat {seat}")
            case "dragon":
                if not t.round_over:
                    accept(ok=t.give_dragon_trick(seat, field_int(req, "to")), what=f"Dragon gift by seat {seat}")
            case _:
                msg = f"unknown op {op!r}"
                raise BridgeError(msg)

    def finish_grand(self) -> None:
        """Enter the Grand Tichu answers, which deals the last six cards."""
        while self.t.phase.name == "GRAND_TICHU":
            self.t.declare_grand_tichu(self.t.current_player, self.grand[self.t.current_player])

    def exchange(self) -> None:
        """Apply the four seats' passes, which starts the play."""
        self.finish_grand()
        for seat in range(SEATS):
            accept(ok=self.t.pass_cards(seat, *self.schupfs[seat]), what=f"exchange of seat {seat}")

    def check_mirror(self, seat: int, req: dict[str, object]) -> None:
        """Check the bot's turn, trick and wish against the app's (``req``)."""
        t = self.t
        top = t.trick.leading_combo
        theirs = sorted(top.cards) if top else []
        ours = sorted(card_list(req.get("trick")))
        if ours == [DOG]:
            ours = []  # the Dog leaves the lead open
        if (seat, ours, req.get("wish")) != (t.current_player, theirs, t.mahjong_wish):
            msg = (
                f"mirror diverged: app seat {seat} trick {ours} wish {req.get('wish')}, "
                f"bot seat {t.current_player} trick {theirs} wish {t.mahjong_wish}"
            )
            raise BridgeError(msg)

    def choose(self, seat: int) -> Move:
        """Return the bot's action in this turn, asking its net once."""
        turn = (seat, len(self.t.play_log))
        if self.chosen is None or self.chosen[0] != turn:
            # An ambiguous Phoenix is offered in the app's reading only.
            legal = [
                action
                for action in self.t.get_policy_legal_actions(seat)
                if action[2] or self.bot.readings(action[0]) is None
            ]
            view = copy.copy(self.t)
            view.get_policy_legal_actions = lambda _: legal
            move = self.bot.ask.ai_select_action(self.bot.net, view, seat, self.bot.cpu, None, self.bot.kind)
            self.chosen = (turn, cast("Move", move))
        return self.chosen[1]

    def wish_with(self, seat: int, move: Move) -> int | None:
        """Ask for the wish as the bot's own table does: once the Mah Jong lies."""
        after = copy.deepcopy(self.t)
        accept(ok=after.play(seat, (move[0], False, move[2])), what=f"bot's own play {move[0]}")
        wish = self.bot.ask.ai_select_mahjong_wish(self.bot.net, after, seat, self.bot.cpu, None, self.bot.kind)
        return cast("int | None", wish)

    def dragon_to(self, seat: int) -> int:
        """Return the opponent who gets the Dragon trick of ``seat``."""
        t = self.t
        if t.round_over:
            # The app still asks when the Dragon trick ends the round; the
            # bot's engine then gives it to the first opponent by itself.
            return (seat + 1) % 2
        accept(ok=t.dragon_give_pending == seat, what=f"Dragon question to seat {seat}")
        to = self.bot.ask.ai_select_dragon_recipient(self.bot.net, t, seat, self.bot.cpu, None, self.bot.kind)
        return int(to)

    def decide(self, kind: str, seat: int) -> Answer:
        """Return the bot's decision of ``kind`` for ``seat``."""
        bot, t = self.bot, self.t
        match kind:
            case "grand":
                return {"call": bot.ask.ai_gt(bot.grand_net, sorted(t.hands[seat]), bot.cpu)}
            case "schupf":
                self.finish_grand()
                table = copy.deepcopy(t)
                table.current_player = seat
                left, partner, right = bot.ask.ai_pass(bot.pass_net, table, seat, bot.cpu, None)
                return {"left": left, "partner": partner, "right": right}
            case "tichu":
                return {"call": t.can_call_tichu(seat) and self.choose(seat)[1]}
            case "play":
                move = self.choose(seat)
                if not move[0]:
                    return {"pass": True}
                return {"cards": move[0], "wish": self.wish_with(seat, move) if MAH_JONG in move[0] else None}
            case "dragon":
                return {"to": self.dragon_to(seat)}
            case _:
                msg = f"unknown decision {kind!r}"
                raise BridgeError(msg)


def accept(*, ok: bool, what: str) -> None:
    """Raise if the bot's engine refused ``what``."""
    if not ok:
        msg = f"the bot's engine refuses the {what}"
        raise BridgeError(msg)


def card_list(value: object) -> list[int]:
    """Read a list of card numbers."""
    if not isinstance(value, list) or not all(isinstance(card, int) for card in value):
        msg = f"not a list of cards: {value}"
        raise BridgeError(msg)
    return cast("list[int]", value)


def main() -> None:
    """Answer the runner's requests until stdin closes."""
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--model", default="checkpoints/tichubot-best.pt", help="a checkpoint of the bot")
    args = parser.parse_args()
    answers = sys.stdout
    # stdout carries the answers only: what the bot prints goes to stderr.
    with contextlib.redirect_stdout(sys.stderr):
        serve(Bridge(Bot(args.model)).handle, answers)


if __name__ == "__main__":
    main()
