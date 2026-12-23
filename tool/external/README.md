# External bots

Duplicate duels against Tichu bots from other projects, in the headless
runner (`--ai=` / `--opponent-ai=`, `lib/headless/ai_specs.dart`):

| spec | bot | licence |
|---|---|---|
| `dave-orr[:bot=NAME]` | [dave-orr/Tichu-ai](https://github.com/dave-orr/Tichu-ai), default `best` (since Dec 2026 `dnet2`: one actor-critic self-play net makes every decision, no search), the bot of tichu.squidbox.com | none published: for private evaluation only |
| `tichubot[:model=NAME]` | [yDiffraction/TichuBot](https://github.com/yDiffraction/TichuBot), default `ppo_r4_2800` (PPO self-play, its strongest) | BSD 2-Clause |

A third connector, for the bots of [tichuengine.com](#tichuenginecom), is a
client of its own: that site deals the cards and referees, so its bots cannot
sit at our table and have no spec here.

Their code is not in this repository. `tool/external/setup.sh` checks out
the commits the bridges were written against under `build/external` (or
`$TICHU_EXTERNAL_DIR`), builds Dave Orr's engine with our bridge
(`dave_orr/tichu_bridge.rs`, needs cargo) and installs TichuBot with its
weights in its own venv (needs uv).
After a change to `dave_orr/tichu_bridge.rs`, run it again: the headless
runner refuses a Dave Orr bridge built from another version of it.

```sh
tool/external/setup.sh
rl/.venv/bin/python -m rl.eval.duel --a="--ai=v12" --b="--opponent-ai=dave-orr" --deals=200
rl/.venv/bin/python -m rl.eval.duel --a="--ai=v12" --b="--opponent-ai=tichubot" --deals=200
```

### Training data against an external bot

`--format=records` works in these games too: the replayable game records
(deal and every action of every finished round, `ais` naming each seat's
bot), so TichuBot's decisions and the rounds' results can feed any trainer
later (`rl/value/value_data.py --records=...`). `rl/data/match_records.py` plays
chunks of matches (two different AIs from both seatings on the same deals)
and uploads the records to the training data store (`rl/README.md`):

```sh
rl/.venv/bin/python -m rl.data.match_records --out-dir=rl/outputs/mix --name=v12-tb \
    --ai=v12 --opponent=tichubot --last=99 --upload-run=mix-v1
rl/.venv/bin/python -m rl.data.training_data_store download --run=mix-v1 \
    --dest=rl/outputs/mix/records
```

A game the bridge abandons keeps the rounds it finished. Per process, v11
against TichuBot plays about 2 rounds per second, TichuBot against itself
about 5, v11 against itself about 1.3.

## How it works

Our engine is the referee. `ExternalAi` (`lib/headless/external_ai.dart`)
starts the bridge and tells it every deal and every applied action; the
bridge replays them in the other project's engine, and when one of the
bot's seats must decide, it asks the bot there, from that seat's view, and
answers with the move. A move our rules forbid, or one of ours the other
engine refuses (the rule sets differ in corners), abandons the game:
headless writes `"abandoned"` in its summary row and `rl/eval/duel.py` drops
both seatings of that deal and reports how many.

Rules of the match, the same for both sides:

- no bombs out of turn (our bots never throw them; Dave Orr's engine
  offers them, the bridge never does), bombs on one's own turn are fine;
- Small Tichu is offered to the external bot before each of its turns
  until it plays its first card; neither bridge's bot calls before the
  exchange;
- TichuBot gives the Dragon to its left opponent, as in its own arena.

Rule differences the bridges translate (both had abandoned games before;
the full list is in [RULES.md](RULES.md)):

- **Mah Jong wish met by the Mah Jong's own straight.** TichuBot's engine
  clears the wish when the straight that holds the Mah Jong also holds the
  wished rank; ours keeps it open. The TichuBot bridge sends such a wish to
  the bot as none and keeps our open wish in its own mirror.
- **Bombs while a wish can be met.** Dave Orr's engine lets any bomb
  through; ours requires a play with the wished rank, bombs included. The
  Rust bridge filters the bot's legal plays to those holding the wished
  rank.

## Results

Duplicate duels, 200 deals × 2 seatings, deal seed 4242, `rl/eval/duel.py`;
win rate and margin (points per game) are v11's, ± one standard error.

| opponent | v11 wins | v11 margin | abandoned |
|---|---|---|---|
| TichuBot `ppo_r4_2800` | 35.8% ± 2.3 | −209 ± 31 | 0 |
| TichuBot, before the wish fix | 32.6% ± 2.1 | −224 ± 28 | 8 |
| dave-orr `best` = `dnet2` (664e4ba, Dec 2026) | 48.2% ± 2.2 | −20 ± 28 | 0 |
| dave-orr old `best` (search + learned calls), before the wish fix | 61.0% ± 2.4 | +411 ± 42 | 14 |

Against `dnet2` v11 is even in card play (+1.5 card points and +3.0 from
double wins per round, 4150 rounds) but loses 5.2 per round on calls:
`dnet2` calls Small Tichu on 0.35 rounds per team against v11's 0.22 and
makes about two thirds of them. Lowering v11's Small Tichu threshold
(`--ai=v11:tichu=X`, shipped 0.08) on the same deals: −0.1 wins 48.2% ±
2.3 (−2 ± 28), −0.25 wins 51.5% ± 2.2 (+8 ± 29); within noise, and not
checked against other opponents, so the shipped threshold stays.

Almost all of the gap to TichuBot (about 23 points per round) comes from
Tichu calls: TichuBot gains about +30 per round from its calls, v11 +6.5;
card points without calls are even. On identical hands where both called
Tichu, TichuBot made 84% of its calls and v11 60%.

## tichuengine.com

`tichuengine_client.dart` plays our AI against the site's Grandmaster bots
through the site's own API. In a duplicate game both our seats play 8 deals
that four all-Grandmaster tables have played; `vs_bots` is our score minus
their average. In November 2026 v10 lost all 11 (-64 a hand).

It is a hobby server and its owner has not been asked: one table at a time,
small samples. It needs one account per seat; tokens come from
`POST https://api.tichuengine.com/api/auth/login` and stay out of the repo.

```sh
kernels/build_native.sh
dart compile exe tool/external/tichuengine_client.dart -o build/bin/tichuengine_client
build/bin/tichuengine_client --mode=duplicate --games=6 --jwt-file=A --jwt-file2=B \
    --out=rl/outputs/tichuengine.jsonl
```

Run it from the repository root. A game that broke off goes on with
`--resume=TABLE` (the table is printed at the start) and the same `--mode`.

The server sends every seat's cards; the client reads only its own seat's
and the public moves. At each decision it rebuilds the hand in our engine,
with the hidden cards guessed so that they explain every move so far, and
asks the AI there. Where the site's moves do not fit our engine:

- **Bomb after the last pass.** The site leaves time for a bomb before the
  trick is taken (duplicate games keep that window); our engine takes the
  trick with the last pass. The rebuilt trick stays open for such a bomb.
- **A move against the wish** that no guess of the hidden cards explains
  counts as played, and the wish stays open.

Our AI never bombs out of turn. It sees the match score in standard games;
in duplicate games, which count points, it always plays from 0-0.
