# Rule differences between the engines

Where the app's engine (`lib/game`), Dave Orr's (`Tichu-ai`,
`src/engine.rs` + `src/combinations.rs`, a port of his production TS engine)
and TichuBot's (`tichubot/game/engine.py` + `tichubot/env/env.py`) disagree,
checked in the code at the commits `setup.sh` pins. "Bridge" says what the
duels do about it.

| # | rule | app | Dave Orr | TichuBot | bridge |
|---|---|---|---|---|---|
| 1 | Mah Jong wish when the Mah Jong's own play holds the wished rank (e.g. 1-2-3-4-5, wish 5) | wish stays open | stays open (the wish is named after the play) | cleared (the wish is set before the cards are checked) | TichuBot bridge sends the wish as none and keeps it open in its mirror |
| 2 | Bombs while the wish can be met | must hold the wished rank too | any bomb allowed | must hold the wished rank | Dave bridge filters the bot's plays to those with the wished rank |
| 3 | Phoenix in an ambiguous full house (K K 5 5 + Phoenix) or straight (3-7 + Phoenix: 2-7 or 3-8) | always the higher reading | the player picks; higher by default, lower on request | always the higher reading | Dave bridge keeps only the higher reading of each card set (was the cause of the remaining abandoned games: our bridge replayed the first match, the lower reading) |
| 4 | Bombs out of turn | engine allows them while a trick is on the table; our bots never throw them | allowed, also after everyone passed and before the trick is taken | none: bombs only on one's own turn | match rule: no out-of-turn bombs for either side |
| 5 | Small Tichu: when | any time before one's first card, also in the Grand Tichu and exchange phases | only in the play phase, before one's first card, and only while nobody has gone out | in the play phase, before each of one's turns until the first card, also after others went out | asked before each of the external bot's turns until it plays; neither bot is asked before the exchange |
| 6 | Grand Tichu | decided in turn order | simultaneous | each seat on its 8 cards, independently | asked per seat; no difference in practice for the bots |
| 7 | Dragon recipient | the winner picks an opponent | the winner picks | the bot has no Dragon decision: its arena always gives it to the left opponent | TichuBot gives it to its left opponent |

The same in all three (checked): Phoenix single is worth 1.5 when led and
half a rank above the card it is played on, never on the Dragon; the Phoenix
itself never meets a wish; a player who can meet the wish may not pass; the
Dog hands the lead to the partner (to the next seat still in if the partner
is out); a trick won by a player who is out passes the lead to the next seat
still in; a double victory ends the round at once; the last player's hand
goes to the opponents and their tricks to the first one out.

## The two bots added in December 2026

- **rumoschilling** (72a37ca): offered an ambiguous Phoenix in the higher
  reading only, as in the app. When a Dragon trick ends the round, its engine
  gives the trick to the first opponent by itself.
- **Tate-kwon94** (checked at 154c3ed, now at be8159f): one opponent out, the Dragon trick goes to the
  other without a choice; the bridge answers so. A Dog played when the partner
  is out and one opponent is left keeps the lead there; the bridge follows the
  app, where it goes to the next seat still in.

Replayed in their engines, the rounds score as in the app (Tate-kwon94: 323
rounds) and the bot sees the same table as in its own program (rumoschilling:
11,492 decisions).

## Which ones are bugs

- **3** was a bug in our Dave Orr bridge, not in his engine: his engine
  reads the cards higher by default and only lower when asked, which
  standard rules allow (the player declares the Phoenix). Fixed in
  `dave_orr/tichu_bridge.rs` (`app_readings`). The app's "always higher"
  never costs anything, since the lower reading beats strictly less.
- **1** is a real rule difference: TichuBot's reading is not the usual one
  (the wish is named after the Mah Jong is played, so it is for a later
  play). The app and Dave Orr agree.
- **2** is a real rule difference: published rules disagree on whether a
  bomb without the wished rank may be played while the wish can be met;
  the app and TichuBot say no, Dave Orr says yes.
- **5** differs only in when calls are allowed: the app also allows a
  Small Tichu in the Grand Tichu and exchange phases, Dave Orr's engine
  forbids it once anybody is out. The bridges only ask during play, so the duels are not
  affected.
