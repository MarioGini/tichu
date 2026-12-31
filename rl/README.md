# Training the AI

Python trains the nets (PyTorch, Linux only); Dart encodes every feature and
plays every game (`lib/headless/`). Nets are `.safetensors` files. What
worked and what did not is in [FINDINGS.md](FINDINGS.md).

| Folder | Contents |
|---|---|
| `common/` | MLP and export (`qnet`), training loop (`training`), headless runner, oracle baseline |
| `data/` | self-play and match records, the Supabase data store, data workers, upgrades of old data |
| `play/` | play net: rollout loop and trainer, transformer play net |
| `ppo/` | PPO self-play: sampled play-net actor, value-transformer critic |
| `value/` | value net and belief net |
| `schupf_calls/` | schupf net |
| `eval/` | duels, style report |
| `schema/` | feature layout shared with Dart |
| `tests/` | checks that CI runs |
| `outputs/` | data and nets of local runs (not in git) |

Run everything as a module from the repo root: `rl/.venv/bin/python -m
rl.<folder>.<module>`. `--help` lists the options, and each file starts with
an example.

## Setup

```bash
uv sync --project rl --group lint
dart compile exe lib/headless/headless.dart -o build/bin/headless
kernels/build_native.sh # optional: native kernels, ~1.4x faster rollouts

# checks (no suppression comments)
rl/.venv/bin/ruff check . && rl/.venv/bin/ruff format --check . && rl/.venv/bin/ty check
rl/.venv/bin/python -m rl.tests.test_rollout_train   # and the others in rl/tests
```

Without access to download.pytorch.org:

```bash
uv venv rl/.venv
VIRTUAL_ENV=rl/.venv uv pip install "torch>=2.15.0" "numpy>=2.5.4" "safetensors>=0.8.0"
```

| Variable | Effect |
|---|---|
| `TICHU_HEADLESS=path` | use another headless binary |
| `TICHU_NATIVE_BF16=0` | float32 instead of bf16 on CPUs with AMX |
| `TICHU_TORCH_THREADS` | limit the trainer's threads |

The scripts use `build/bin/libmlp_kernel.so` when it exists. Build it on each
machine (`-march=native`). The MLP kernel gives bit for bit the same scores.
The transformer kernel rounds differently with AVX-512, without it, and in
bf16, so compare bots on one machine with the same flags. bf16 makes a v11
match about 1.25x faster, at an RMS cost of 0.25 points per value.

### AMD GPU (ROCm)

```bash
UV_PROJECT_ENVIRONMENT=.venv-rocm uv sync --project rl --no-default-groups --group rocm
sudo usermod -aG render,video $USER   # then log in again
rl/.venv-rocm/bin/python -m rl.value.value_train ...
```

The `rocm` group is built for the Radeon 780M (`gfx1103`). For another GPU,
change the target in `rl/pyproject.toml` (`rocminfo | grep gfx`) and run
`uv lock --project rl`. The `download.pytorch.org` wheels lack `gfx1103` and
need `HSA_OVERRIDE_GFX_VERSION=11.0.0`: about 1.5x faster, but unsupported,
and one of two runs hung the GPU. If `journalctl -k` shows `MES failed to
respond to msg=REMOVE_QUEUE`, boot with `amdgpu.cwsr_enable=0` or update
`linux-firmware` (ROCm/TheRock issues 9253 and 9285).

## The bot

v12 (`--ai=v12`), one definition for the app and the headless runner
(`ShippedBots.config`), its nets in `assets/bots/`:

| Part | Net |
|---|---|
| Play | `tichu_q_ppo3` |
| Schupf | `tichu_schupf_net` (any card to anyone) |
| Tichu / Grand Tichu | `tichu_call_v12`, `tichu_grand_v12` |
| Search | halving over the whole round with 56 rollouts, the play net's scores standardised as its prior, and the one-on-one solver; worlds dealt as whole hands from `tichu_belief_v7`, rollouts cut after 8 actions and finished by `tichu_value_v2`; a rollout counts by the chance of winning the match (`MatchChance`, table from `rl/value/match_chance.py`) |

Only nets of the current feature layout load (`rl.schema.upgrade_net` widens
v9 nets); older nets and bots (v11 and before) are in git history. `BotAgent`
keeps the hard rules (go out when you can, honour the wish, never go out ahead
of a calling partner). The wish and the Dragon gift are hand-written
(`lib/agents/ai_strategy.md`).

A play net with belief inputs carries its belief net in its own file
(`belief.*`, `embed_belief` in `common/qnet.py`) and always runs with that
one, whatever belief the search uses. An older file without one is refused;
add the belief it was trained with:

```bash
rl/.venv/bin/python -c "from pathlib import Path; from rl.common.qnet import *; \
embed_belief(Path('old_play.safetensors'), load_belief_net(Path('belief.safetensors')))"
```

## Feature schema

`schema/feature_spec.json` (v10) is the single source of truth: 376 state and
58 action inputs. Dart is the only encoder (`lib/agents/nn/feature_encoder*.dart`),
and `test/agents/feature_layout_test.dart` checks it against the spec. To
change it, edit the JSON, then the Dart encoder, then run the Dart tests.

Old data must come along. Add an upgrade to `UPGRADES` in
`data/data_upgrade.py`, or list the group in `UNRECOVERABLE`. Never train new
inputs on fresh data alone.

## Play net: the rollout loop

```bash
rl/.venv/bin/python -m rl.play.rollout_loop --out-dir=rl/outputs/loop --iterations=6 \
  --init-policy=<net> --opponent-nets="assets/bots/tichu_q_ppo3.safetensors;<older net>" \
  --mixed-episodes=1700 --self-episodes=500 --shards=2 \
  --gate=panel --duel-deals=600 --epochs=3 --upload-run=loop
```

Each iteration:

1. **Labels.** `headless --rollout-rate` plays every legal action of a
   sampled decision to the end of the round on the same deal.
2. **Training.** `rollout_train` fits the advantages within each decision on
   the caches of all iterations (older ones weigh less, `--recency`), holds
   out whole matches and starts from the previous net.
3. **Gate.** The candidate must beat a panel of opponents by `--promote-z`
   standard errors.

Steps whose output exists are skipped, so the loop can be killed and
restarted. `--publish-run` lets `rl.data.data_worker` generate data on other
machines, and `--schupf-episodes` retrains the schupf net as well.

### A clone of TichuBot (behaviour cloning)

A play net trained to choose what TichuBot chose in the recorded games
(`mix-v1`, its seats of tb-tb and v11-tb): a stand-in for TichuBot where
the real one cannot run, as an opponent of the rollout loop or in a
search's simulations (`v12:net=PATH`).

```bash
dart compile exe lib/headless/clone_rows_from_records.dart -o build/bin/clone_rows
xzcat run.games.jsonl.xz | build/bin/clone_rows --ai=tichubot --rate=0.1 > outputs/clone/rows/run.bin
rl/.venv/bin/python -m rl.play.clone_train --rows=outputs/clone/rows \
    --init-from=assets/bots/tichu_q_ppo3.safetensors --output=outputs/clone/tb_clone1.safetensors --epochs=3
```

From 667k rounds at rate 0.1 (1.95M decisions with at least two legal
actions; 170 short straight-flush bombs had no action of the play net then):
held-out agreement with TichuBot's move 82.8 % (nll 0.531) after 3 epochs,
from v10's 68.3 %.

## Play net: PPO self-play

The actor is the play net, its scores divided by a temperature the logits
of a softmax it samples from (`headless --policy-temperature=T`, T in
points). The critic is the value transformer, which sees every hand; it
predicts the round's outcome without the calls, and the trainer adds the
calls' bonuses from who goes out first, as the search's leaves do. Actor and
critic are separate nets (an asymmetric actor-critic, as TichuBot and Dave
Orr's dnet2).

```bash
dart compile exe lib/headless/headless.dart -o build/bin/headless
dart compile exe lib/headless/ppo_rows_from_records.dart -o build/bin/ppo_rows
rl/.venv/bin/python -m rl.ppo.ppo_loop --out-dir=rl/outputs/ppo1 --chunks=100 --chunk-matches=1000
```

Each chunk:

1. **Self-play.** All four seats play the current actor, sampled; calls,
   schupf (`--gen-args`, default the 2+HC Odd rule), wish and Dragon as in
   v11. The game records are kept (`records/`).
2. **Rows.** `ppo_rows` replays the records: per play decision the actor's
   inputs and choice, the critic's inputs (true holders, calls, who is out
   first) and how the round ended.
3. **Update.** Advantages: per seat and round, the lambda-return over the
   seat's own decisions, ending at the round's result with the call bonuses,
   minus the critic's value. One clipped PPO update of the actor (stopped
   early past `--target-kl`), then one pass of the critic on the outcomes.
   The first `--critic-warmup` chunks train only the critic. Each chunk is
   used once; no gate.

The update runs on the GPU when torch sees one (`rl/.venv-rocm`, see Setup), else
on the CPU (the critic's values in bf16 where it has AMX or AVX-512 BF16); the replay runs in `--shards` processes.

Every `--eval-every` chunks the greedy actor duels the starting actor. A
stopped loop resumes from `state.pt`. The trainer and Dart must use the
same temperature: the update recomputes the sampling probabilities from the
net.

Options worth knowing:

- `--reward=match`: the reward is the match won, not the round's points: a
  P(win) table by both totals (`ppo/match_value.py`, from the chunk's own
  rounds) turns each round's end into the change of the win chance.
- `--call-actor`, `--grand-actor`: the Tichu and Grand Tichu calls learn
  too (`ppo/call_actor.py`: the heuristic's margin plus a learned
  correction). Whole AIs take them as `tichu-actor=PATH`, `grand-actor=PATH`.
- `--entropy=0`: the net trains for the greedy play it is judged by; with a
  bonus (0.05) PPO settles where bonus and reward cancel (FINDINGS).
- `--holders=W`: an extra task, who holds each unseen card, read from the
  second hidden layer (`ppo/holders.py`). `python -m rl.ppo.widen` widens a
  net so that it still plays the same.
- `--pool-share=S`: that share of the matches is against earlier versions of
  the actor (one joins every `--pool-every` chunks).
- `--magnet=W`: a pull towards an earlier actor, moved up every
  `--magnet-every` chunks, in place of the entropy bonus (`ppo/magnet.py`).
- Each evaluation also duels the play net alone (`vs_init_play`, both sides
  with the heuristic's calls), on fresh deals every time.

Not yet: schupf, wish and Dragon as actors of their own, and play nets
with belief inputs.

`tichu_q_ppo3` is the best actor, `tichu_critic_ppo3` its critic (FINDINGS, PPO
run 5; the critic is not in the app). They learned with the shipped schupf and
calls fixed; the run's command, from the nets before:

```bash
N=assets/bots
rl/.venv/bin/python -m rl.ppo.ppo_loop --out-dir=rl/outputs/ppo --reward=match --entropy=0 --lam=0.5 \
  --init-actor=$N/tichu_q_ppo3.safetensors --critic=$N/tichu_critic_ppo3.safetensors \
  --temperature=5 --actor-lr=1e-4 --epochs=2 --batch=2048 --critic-warmup=0 --critic-fraction=0.1 \
  --chunks=40 --chunk-matches=2000 --eval-every=0 --shards=4 \
  --gen-args="--schupf-net=$N/tichu_schupf_net.safetensors --tichu-actor=$N/tichu_call_v12.safetensors --grand-actor=$N/tichu_grand_v12.safetensors"
# the play nets alone, both sides with v12's schupf and calls (search=off: no search, no endgame solver)
rl/.venv/bin/python -m rl.eval.duel --a="--ai=v12:search=off,net=rl/outputs/ppo/actor.safetensors" \
  --b="--opponent-ai=v12:search=off" --deals=2500 --shards=4
```

## Is the search a teacher?

Before a net is trained on a search's moves: are they better than its own? `search_check`
takes decisions from recorded games and plays the net's move and the search's out with
the real hands, which the search does not see (one file per core, side by side):

```bash
dart compile exe lib/headless/search_check.dart -o build/bin/search_check
build/bin/search_check --net=NET --rate=0.05 --native-kernel=build/bin/libmlp_kernel.so --native-bf16 \
  --search=budget=56 --search=budget=448,leaf=none < games.jsonl > rows1.jsonl
rl/.venv/bin/python -m rl.eval.search_check rows*.jsonl
```

## Teaching the play net from the search

`search_labels` plays every candidate move of a decision out in the same deals of the
hidden cards (belief net), `play/search_train.py` moves the net towards the better ones,
held near where it started. It scores matches held out in points per decision, but only a
duel without search counts:

```bash
dart compile exe lib/headless/search_labels.dart -o build/bin/search_labels
build/bin/search_labels --net=NET --rate=0.25 --worlds=8 \
  --native-kernel=build/bin/libmlp_kernel.so < games.jsonl > rows/1.bin   # one per core
rl/.venv/bin/python -m rl.play.search_train --data='rows/*.bin' --init=NET --output=taught.safetensors
```

## Value net

`tichu_value_v2` is a rank-token transformer (dim 128, 4 layers,
0.57 M parameters). It sees all four hands and predicts the round's outcome.
It was trained on rollout results (held-out RMSE 76.2 points), then refined
for one epoch on TD(0.8) targets that it recomputes itself (76.1): v1,

```bash
rl/.venv/bin/python -m rl.value.value_train --data='rl/outputs/value_all/*.npz' \
    --output=rl/outputs/value_td_nets/rk_td.pt --arch=transformer \
    --rank-tokens --hands-only --context --head=factored --dim=128 --layers=4 \
    --epochs=1 --lr=0.0002 --batch=1024 --val-files=20 \
    --init=rl/outputs/value_td_nets/rk_all.pt --td-lambda=0.8 --relabels=1
rl/.venv/bin/python -m rl.value.value_export --net=rl/outputs/value_td_nets/rk_td.pt \
    --output=rl/outputs/value/value_v1.safetensors
```

v2 goes on from it (`--init`, `--td-lambda=0.8`): 3 passes over 4.6 M positions
of current games without search, one over 16.7 M new ones (lr 2e-4), then 3 over
1.6 M positions of v12 playing itself with its search (made as for the belief
net; lr 1e-4 down to 5e-6). Its error on held-out games with search fell from
62.5 to 62.0 points in the last two steps.

On the web its encoder and the belief net's run as wasm SIMD (`kernels/build_web.sh`).

## Schupf net and calls

The schupf net (Dart `SchupfNet`) scores every card for left, partner and
right: no odd/even rule, no high card for the partner by rule. It and the two
call actors learned to decide as TichuBot `ppo_r4_2800` (BSD-2-Clause) does, on
3 M random hands and on recorded games. The app also offers two passing rules
(`BotSchupf`). A new schupf needs a new belief net.

## Belief net

`tichu_belief_v7`, a transformer that also reads the round's moves in order
(`rl/value/belief_transformer.py`), predicts who holds each unseen card, and (`--structure`)
each player's bombs and number of high cards. Its hand head
(`rl/value/hand_head.py`) deals the search's worlds as whole hands
(`WorldSampler.hands`): card by card, each given the ones dealt before it.
The net reads the passes (the exact cards I gave, and to whom), so it learns from games with the schupf
the app plays, and last from games of the app's bot with its search:

```bash
# the script runs build/bin/headless_run, a copy of headless that a rebuild does not touch
cp build/bin/headless build/bin/headless_run
# 160 k matches
SCHUPF_ARGS="--schupf-net=$N/tichu_schupf_net.safetensors --tichu-actor=$N/tichu_call_v12.safetensors \
  --grand-actor=$N/tichu_grand_v12.safetensors" rl/data/selfplay_records.sh rl/outputs/belief 1 200 4
rl/.venv/bin/python -m rl.value.value_data --out-dir=rl/outputs/belief/rows \
    --records='rl/outputs/belief/records/*.games.jsonl.xz' --rate=0.05 --shards=4 --moves
# 6 to 10 epochs, one per call, each from the last (--init), lr 7e-4 down to 7e-5
rl/.venv/bin/python -m rl.value.belief_train --data='rl/outputs/belief/rows/*.npz' \
    --output=rl/outputs/belief/belief.safetensors --arch=transformer --epochs=1 --lr=1e-3 --structure=0.5
# games with the search (5 x slower without the two --native flags), their rows at --rate=0.5,
# 2 more epochs on them with --init, lr 1e-4
build/bin/headless --ai=v12 --opponent-ai=v12 --seed=1 --episodes=20 --target-score=1000 --format=records \
    --native-kernel=build/bin/libmlp_kernel.so --native-bf16 --output=rl/outputs/belief/search/c00001.games.jsonl
# then the hand head, into a copy of the net's file
rl/.venv/bin/python -m rl.value.hand_head --data='rl/outputs/belief/rows/*.npz' --tokens=rl/outputs/belief/tokens \
    --belief=rl/outputs/belief/belief.safetensors --output=rl/outputs/belief/belief_hands.safetensors  # --init=OLD: go on from its head
```

Held out on games with the search, in nats per unseen card I did not pass: v7 0.783, v6 0.816. The former v2,
trained on games with the 2+HC Odd rule, was worse than uniform there (1.054):
`belief_train --compare=OLD` shows in a minute whether a retrain is due.

## Data

Game records (deal and every action, `*.games.jsonl.xz`) are the compact form
of all training data: every trainer's rows can be rebuilt from them by
replay. Keep the records; delete the rows.

They are stored in Supabase: private bucket `rl-training-data`, listed in the
table `rl_training_files`. Access needs `SUPABASE_SECRET_KEY`.

```bash
rl/.venv/bin/python -m rl.data.training_data_store list
rl/.venv/bin/python -m rl.data.training_data_store upload --run=v10 rl/outputs/v10/data/*.npz
rl/.venv/bin/python -m rl.data.training_data_store download --run=v10 --dest=rl/outputs/v10/data
rl/.venv/bin/python -m rl.data.training_data_store delete --run=<run>
```

Runs of records, written by `rl.data.match_records` (files end in `a` or `b`
for the two seatings):

- `tichubot-v11`: v11 against TichuBot `ppo_r4_2800`, 4000 matches.
- `mix-v1`: TichuBot against itself (`tb-tb`, 43 000 matches), v11 against
  TichuBot (`v11-tb`, 27 400), v11 against itself (`v11-v11`, 5800).

Both were written before the Phoenix's rank was recorded, so a few replays
throw where a straight or full house is ambiguous (11 of the 274 `v11-tb`
files). Skip the rest of such a file.

## Evaluation

```bash
# side B defaults to v12, the app's bot
rl/.venv/bin/python -m rl.eval.duel --a="--ai=v12:value=V.safetensors" --deals=600
# single nets, without search
rl/.venv/bin/python -m rl.eval.duel --a="--nn-policy=A.safetensors" --deals=1000
```

Duels are duplicate: every deal is played with both seatings. The result is
the share of matches won and the margin per match, each with its standard
error. Ship rule: the new bot wins 60–70 % against the shipped one.

Ship a net in float16: `rl/.venv/bin/python -m rl.common.half_net assets/bots/NET.safetensors`
halves the web app's download (the shipped nets are; the four MLPs then differed in 2 of 47,725 decisions).

AI names are in `lib/headless/ai_specs.dart`; external bots are described in
[tool/external/README.md](../tool/external/README.md). `rl.eval.style_report`
profiles how a bot plays.

## Search at decision time

`EndgameSearcher` (`lib/agents/endgame_search.dart`) runs after the bot has
chosen its move.

- **Worlds.** The unseen cards are dealt again, weighted by the belief net.
- **Halving** (`halving_search.dart`). 56 rollouts per decision. Each round
  plays the surviving moves in the same new worlds and keeps the better half
  by the mean plus the net's Q. The net's move always survives. Another move
  is played only if it beats it by the margin and one standard error.
  The shipped bots read the net's Q as points (`PriorScale.points`). A PPO
  net's scores are logits x temperature, whose scale grows with training;
  `prior=z,pw=W` in an `--ai` spec standardises them within each decision
  (`PriorScale.standardized`, W points per standard deviation), so the
  search leans on the net the same whatever its scale (FINDINGS.md).
- **Solver** (`endgame_table.dart`). One-on-one endgames are solved exactly:
  every combination of both hands and every wish of the Mah Jong. Lead
  positions are stored by the two hands, the leader, the points that can
  still change team and the wish while a hand can still fulfil it. Up to 23
  cards and 1 000 000 nodes; beyond that the search decides. A Dragon trick
  goes to the opponent still holding cards.

The headless runner has a flag for every setting, most with an
`--opponent-*` twin; `build/bin/headless --help` lists them. Searching makes
a match 4–10x slower, so rollout training data is generated without it.
