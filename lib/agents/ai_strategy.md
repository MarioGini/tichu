# How the bots decide

A bot is a [BotAgent](bot_agent.dart), built by
[BotConfig.build](bot_config.dart): the one way bots are made, by the app
([app_bots.dart](app_bots.dart), [shipped_bots.dart](shipped_bots.dart)),
the authority server and the headless runner. Each decision has its own
component behind its own interface, so a learned one can replace any
hand-written one:

| Decision | Interface | Learned | Hand-written (rules below) |
|---|---|---|---|
| Play / pass | [PlayPolicy](play_policy.dart) | play net ([NnPlaySelectionStrategy](nn/nn_play_selection_strategy.dart)); the endgame search on top | none: every bot plays with a net |
| Tichu / Grand Tichu calls | [TichuCallStrategy](tichu_call_strategy.dart) | call actors ([PolicyTichuCallStrategy](nn/tichu_call_actor.dart), the shipped bot) | R1, `DefaultTichuCallStrategy` |
| Schupf | [SchupfStrategy](schupf_strategy.dart) | schupf net ([SchupfNet](nn/schupf_net.dart), the shipped bot), or a scorer of candidate passes ([NnSchupfStrategy](nn/nn_schupf_strategy.dart)) | R2, `RuleSchupfStrategy` (an option of the app) or `DefaultSchupfStrategy` (the "Best card" option) |
| Mah Jong wish | [WishStrategy](wish_strategy.dart) | — | R3, `DefaultWishStrategy` |
| Dragon gift | [DragonGiveStrategy](dragon_give_strategy.dart) | — | R4, `DefaultDragonGiveStrategy` |

To add a learned component: implement its interface, then give
`BotConfig` a field for it and choose it in `BotConfig.build`.

The app waits for its nets: `AppBots.load` starts once the home screen shows and
everything that plays with the bots awaits it (`HomeScreen.loadBots`).
The search's two nets follow in the background (`AppBots.loadSearch`); until then
the bots play their play net's moves.
Tests play with `testBots` (the shipped play net, `test/utils/test_bots.dart`).

---

## Hard rules (every bot)

Applied before the play policy is asked
([bot_turn_rules.dart](bot_turn_rules.dart), `botTurnOptions`); the
policy chooses only among what is left, and a search only among
`searchableActions`:

- Nothing beats the trick, or the hand is empty: pass.
- A turn that violates an active wish is never offered
  ([../game/turn/legal_plays.dart](../game/turn/legal_plays.dart)). What is
  offered is a shortlist of the legal plays ([bot_plays.dart](bot_plays.dart)).
- When a turn plays out the whole hand, only the finishing turns are
  offered (no pass).
- The partner called (Grand) Tichu, has cards left and nobody is out yet:
  never go out ahead of them; pass if every turn would, and when leading
  play anything but the last cards.
- No (Grand) Tichu call after the partner called one.
- Tichu is decided with the bot's first card: while it passes it keeps the
  option (`BotAgent.selectAction`).

---

## Hand-written rules

### R1 — Tichu calls (`DefaultTichuCallStrategy`)
- Never before the schupf.
- Grand Tichu when the first eight cards reach strength 5:
  `3 Dragon + 3 Phoenix + 1/Ace + 1/3 per King or Queen + 2/four of a kind
  - 1 Dog` (Dragon + Phoenix calls; a bomb alone never does).
- Tichu at the first opportunity when
  `strength = Dragon + 0.8 Phoenix + 0.7/Ace + 1.2/bomb + 0.2/King
  - 0.35 * plays-to-go-out - 0.7 if holding the Dog` reaches -0.1
  (0.5 when an opponent already called), calibrated on exact
  counterfactual call values.

### R2 — Schupf
`RuleSchupfStrategy`: tichuengine.com's 2+HC Odd to the
partner (bot or human), Fuegi's order to the opponents; the team's search reads the
partner's promise ([partner_convention.dart](partner_convention.dart)).

`DefaultSchupfStrategy`:
- Reject schupf when hand has <3 cards.
- An opponent called (Grand) Tichu and the partner did not: give that
  opponent the Dog.
- Fill opponent slots with the lowest normal cards, odd ranks left and even
  ranks right, so an opponent never gets two cards of one rank from us.
- Never break up a bomb when another card can be passed.
- Partner card: partner called, so pass the strongest non-Dog card. I
  called or hold a Tichu hand (R1), so pass a low card. Otherwise pass the
  strongest normal card (`bestToPartner`: always the strongest).

### R3 — Mah Jong wish (`DefaultWishStrategy`)
- The rank passed to the next opponent, else to the other one, while that card
  is unplayed; else the highest rank, A down to 2, that others may hold.
- Only ranks the own hand lacks, never the one passed to the partner. No wish
  from an unknown card once an opponent is out and the partner is not.

### R4 — Dragon gift (`DefaultDragonGiveStrategy`)
- Prefer giving Dragon to opponent without Tichu call.
- If symmetric, give to the opponent with more cards; the right one on a tie.

The partner sits at `(seat + 2) % 4`, the opponents at `+ 1` (left) and
`+ 3` (right).

---

## Tests

- Hard rules and the agent's wiring:
  [bot_agent_test.dart](../../test/agents/bot_agent_test.dart)
- Tichu calls:
  [tichu_call_strategy_test.dart](../../test/agents/tichu_call_strategy_test.dart)
- Schupf:
  [schupf_strategy_test.dart](../../test/agents/schupf_strategy_test.dart),
  [rule_schupf_strategy_test.dart](../../test/agents/rule_schupf_strategy_test.dart)
- Wish:
  [wish_strategy_test.dart](../../test/agents/wish_strategy_test.dart)
- Dragon gift:
  [dragon_give_strategy_test.dart](../../test/agents/dragon_give_strategy_test.dart)
