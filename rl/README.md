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
| `schupf_calls/` | schupf and Tichu-call nets |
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

## The bots

| | Play net | Schupf | Search |
|---|---|---|---|
| v10 (`--ai=v10`) | `tichu_q_v10` | `tichu_schupf_v5`, extended candidates | halving search at ≤ 12 cards, worlds from `tichu_belief_v2` card by card, one-on-one solver |
| v11 (`--ai=v11`) | `tichu_q_v10` | the 2+HC Odd rule (`RuleSchupfStrategy`) | the same over the whole round, rollouts cut after 8 actions and finished by `tichu_value_v1`, worlds from the structured sampler |
| v12, shipped (`--ai=v12`) | `tichu_q_ppo2` | the schupf net `tichu_schupf_net` (any card to anyone), calls `tichu_call_v12` and `tichu_grand_v12` | v11's, the play net's scores standardised as its prior; twice the rollouts (112), worlds from `tichu_belief_v4`; it also decides the Tichu call (64 worlds played out with and without it) |

`ShippedBots.config` builds v12 and `ShippedBots.v11` v11, for the app and the
headless runner. `--ai=v11:schupf=net` uses v10's schupf net in v11. The nets are in
`assets/bots/`; only nets of the current feature layout load
(`rl.schema.upgrade_net` widens v9 nets), and older ones are in git history. `SmartAiAgent` keeps the hard rules (go out when you can,
honour the wish). The wish is heuristic, up to v11 the calls too.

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
rl/.venv/bin/python -m rl.play.rollout_loop --out-dir=rl/outputs/v10 --iterations=6 \
  --init-policy=<net> --schupf-net=assets/bots/tichu_schupf_v5.safetensors \
  --opponent-nets="assets/bots/tichu_q_v10.safetensors;<older net>" \
  --mixed-episodes=1700 --self-episodes=500 --shards=2 \
  --gate=panel --duel-deals=600 --epochs=3 --upload-run=v10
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

### Transformer play net (expert iteration)

A play head on the value net's trunk, trained on the search's own values:

```bash
# 1. the value-search AI's searched decisions
build/bin/headless --ai=value-search:value=V.safetensors --opponent-ai=v10 \
    --mixed --episodes=200 --play-rows=rl/outputs/play/rows01.jsonl
# 2. train from the value net's .pt; --belief-net: the belief of the AI that wrote the rows
rl/.venv/bin/python -m rl.play.play_train --data='rl/outputs/play/*.jsonl' \
    --value-net=V.pt --belief-net=assets/bots/tichu_belief_v2.safetensors \
    --output=rl/outputs/play/play.safetensors
# 3. duel, then repeat with the new net in step 1
rl/.venv/bin/python -m rl.eval.duel \
    --a="--ai=value-search:value=V.safetensors,play=rl/outputs/play/play.safetensors"
```

### A clone of TichuBot (behaviour cloning)

A play net trained to choose what TichuBot chose in the recorded games
(`mix-v1`, its seats of tb-tb and v11-tb): a stand-in for TichuBot where
the real one cannot run, as an opponent of the rollout loop or in a
search's simulations (`v11:net=PATH`).

```bash
dart compile exe lib/headless/clone_rows_from_records.dart -o build/bin/clone_rows
xzcat run.games.jsonl.xz | build/bin/clone_rows --ai=tichubot --rate=0.1 > outputs/clone/rows/run.bin
rl/.venv/bin/python -m rl.play.clone_train --rows=outputs/clone/rows \
    --init-from=assets/bots/tichu_q_v10.safetensors --output=outputs/clone/tb_clone1.safetensors --epochs=3
```

From 667k rounds at rate 0.1 (1.95M decisions with at least two legal
actions; 170 short straight-flush bombs have no action of the play net):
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
on the CPU; the replay runs in `--shards` processes.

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
- Each evaluation also duels the play net alone (`vs_init_play`, both sides
  with the heuristic's calls), on fresh deals every time.
- `--call-boost=B`, `--grand-boost=B`: in training the actor's seats call
  as the heuristic plus `B` on the logit, drawn (2: about 1.7 times the
  calls, TichuBot's rate), so the play net learns to make and to defend
  far more calls. The evaluations call by the heuristic.
- `--pool-share=S`: that share of the matches against a frozen earlier
  actor (greedy, the heuristic's calls): the starting actor or one kept
  every `--snapshot-every` chunks (`pool/`), as TichuBot's opponent pool.
  With `--opponent-ai=tichubot` and `--opponent-share` some go to TichuBot.

### Calls against a panel

The call actors of a PPO run learn in self-play, against a defender that
plays as they do. Against TichuBot, which stops calls much more often,
ppo2's learned Grand Tichu calls lose (Dec 2026: ppo2 net with the heuristic's
calls −171 per match, with both learned calls −278). `ppo/call_loop.py`
keeps the play fixed, a whole AI with its search (`--ai`, by default v11
with the ppo2 net), and learns only its calls, from matches against
several opponents (`--opponent=SHARE:SPEC`, `self` for the learner itself);
`headless --sample-calls` draws the calls of `--ai` specs with
`tichu-actor=` / `grand-actor=`. Returns are taken from the round's end
(`--lam=1`) and the critic keeps learning on the panel's games.

```bash
dart compile exe lib/headless/ppo_rows_from_records.dart -o build/bin/ppo_rows
rl/.venv/bin/python -m rl.ppo.call_loop --out-dir=rl/outputs/calls1 --chunks=40 \
  --opponent=0.6:tichubot --opponent=0.15:dave-orr --opponent=0.25:self --eval=tichubot --eval=self
```

`ppo/first_out.py` learns the same calls with far less noise: per kind,
a net predicts who goes out first and the rest of the round's points from
the call inputs and whether the seat calls, on every seat-round of the
learner in such records (called or not). The gain of calling (bonus times
2 P(first) - 1, plus the change in the rest) is distilled into call actors
(`tichu_actor.safetensors`, `grand_actor.safetensors`); the summary gives
the calibration per opponent.

```bash
rl/.venv/bin/python -m rl.ppo.first_out --records='rl/outputs/calls1/records/*.xz' --out-dir=rl/outputs/first_out1
```

Not yet: schupf, wish and Dragon as actors of their own, and play nets
with belief inputs.

`assets/bots/tichu_q_ppo2.safetensors` is the best actor, with its call
actors `tichu_call_ppo2`, `tichu_grand_ppo2` and critic
`tichu_critic_ppo2` (FINDINGS, PPO run 4). None of them is in the app. To go
on from them:

```bash
N=assets/bots
rl/.venv-rocm/bin/python -m rl.ppo.ppo_loop --out-dir=rl/outputs/ppo3 --reward=match --entropy=0 --lam=0.5 \
  --init-actor=$N/tichu_q_ppo2.safetensors --critic=$N/tichu_critic_ppo2.safetensors \
  --call-actor --grand-actor --init-call-actor=$N/tichu_call_ppo2.safetensors \
  --init-grand-actor=$N/tichu_grand_ppo2.safetensors --temperature=5 --actor-lr=1e-4 --epochs=2 \
  --batch=2048 --call-lr=3e-4 --critic-warmup=0 --critic-fraction=0.1 --chunk-matches=2000 \
  --eval-opponent-args="--opponent-schupf-rule --opponent-policy=$N/tichu_q_ppo1.safetensors" --eval-deals=5000
```

`assets/bots/tichu_q_ppo1.safetensors` is the actor before it (run 3 in
FINDINGS: about 0.6 M self-play rounds, 61 % against v10's play net without
search), `tichu_critic_ppo1` its critic; the duels measure against it.

## Value net

`tichu_value_v1` is the rank-token transformer `rk_td` (dim 128, 4 layers,
0.57 M parameters). It sees all four hands and predicts the round's outcome.
It was trained on rollout results (held-out RMSE 76.2 points), then refined
for one epoch on TD(0.8) targets that it recomputes itself (76.1):

```bash
rl/.venv/bin/python -m rl.value.value_train --data='rl/outputs/value_all/*.npz' \
    --output=rl/outputs/value_td_nets/rk_td.pt --arch=transformer \
    --rank-tokens --hands-only --context --head=factored --dim=128 --layers=4 \
    --epochs=1 --lr=0.0002 --batch=1024 --val-files=20 \
    --init=rl/outputs/value_td_nets/rk_all.pt --td-lambda=0.8 --relabels=1
rl/.venv/bin/python -m rl.value.value_export --net=rl/outputs/value_td_nets/rk_td.pt \
    --output=assets/bots/tichu_value_v1.safetensors
```

On the web its encoder runs as wasm SIMD (`kernels/build_web.sh`).

## Schupf net and calls

The schupf net (Dart `SchupfNet`) scores every card for left, partner and
right and may pass any card to anyone: no odd/even rule, no high card for the
partner by rule. It starts as a copy of TichuBot `ppo_r4_2800`'s schupf,
learned from labelled random hands (no games: 3 M hands in minutes), and is
then tuned on our own bot's results: several passes per hand, drawn from the
net, each played out on the same deal. The call actors are tuned the same way:
each decision played out with and without the call.

```bash
# labels from TichuBot (its own venv, tool/external/setup.sh)
(cd build/external/TichuBot && .venv/bin/python \
    ../../../tool/external/tichubot_schupf_labels.py --hands=1000000 --seed=1 \
    --output=../../../rl/outputs/schupf_net/labels/1.npz)
rl/.venv/bin/python -m rl.schupf_calls.schupf_net_train \
    --labels=rl/outputs/schupf_net/labels --output=$NET
# passes played out by our bot, then the tuned net
build/bin/headless --format=bc-jsonl --skip-play-rows --episodes=250 --nn-policy=$PLAY \
    --tichu-actor=$TICHU --grand-actor=$GRAND --schupf-net=$NET --schupf-rollout-rate=1 \
    --schupf-candidates=8 --schupf-temperature=1.5 --output=tune/1.jsonl
rl/.venv/bin/python -m rl.schupf_calls.schupf_net_tune --init=$NET --jsonl='tune/*.jsonl' --output=$TUNED
# the calls: --counterfactual-calls instead of --schupf-rollout-rate
rl/.venv/bin/python -m rl.ppo.call_tune --kind=tichu --init=$TICHU --jsonl='calls/*.jsonl' --output=$TICHU2
```

The bot's own Tichu decision is searched (`EndgameSearch.callWorlds`): it calls
when the mean advantage of calling over 64 belief worlds, plus 4.5 times the
actor's logit, minus 35, is positive. The weights are a least-squares fit of the
true advantage; its data are `--counterfactual-calls --pimc-worlds=64
--belief-net=$BELIEF` rows (`call_advantages` next to `cf`). `--call-label-ai=v12`
adds the result with both branches played by the searching bot (`search_cf`).
In specs: `cw=64,cl=4.5,cb=-35` (`cw=0`: the actor alone).

## Belief net

`tichu_belief_v2` predicts who holds each unseen card. With `--structure` it
also predicts each player's bombs and number of high cards, which
`WorldSampler.structured` matches when it deals the search's worlds. It
learned from games in which everyone passes by the 2+HC Odd rule, so it
reads the passes the way the app plays them.

```bash
# the script runs build/bin/headless_run, a copy of headless that a rebuild does not touch
cp build/bin/headless build/bin/headless_run
# 200 k matches -> 7.6 M rows
SCHUPF_ARGS=--schupf-rule rl/data/selfplay_records.sh rl/outputs/bv2 1 200 4
rl/.venv/bin/python -m rl.value.value_data --out-dir=rl/outputs/bv2/rows \
    --records='rl/outputs/bv2/records/*.games.jsonl.xz' --rate=0.05 --shards=4
# 6 epochs, one per call, each from the last (--init), lr 1e-3, 7e-4, 5e-4, 3e-4, 2e-4, 1e-4
rl/.venv/bin/python -m rl.value.belief_train --data='rl/outputs/bv2/rows/*.npz' \
    --output=rl/outputs/bv2/belief_v2.safetensors --epochs=1 --lr=1e-3 --structure=0.5
```

Held out, in nats per unseen card: uniform 0.971, v1 0.926, v2 0.815.

`tichu_belief_v4` is v2 trained on with 160 k matches of the bots with the
schupf net (`SCHUPF_ARGS="--nn-policy=$PLAY --schupf-net=$NET --tichu-actor=$TICHU
--grand-actor=$GRAND"`; 8 minutes of games per 60 k): v3 after 4 epochs on the first
60 k (lr 5e-4), then 2 epochs each on all at 7e-4, 5e-4, 3e-4, 1.5e-4, 7e-5. On those
games uniform is 0.945, v2 **1.054**, v3 0.829, v4 0.818. The net reads the passes, so
**a new schupf needs a new belief net** (`belief_train --compare=OLD` shows it in a
minute). v12 uses v4; bots that pass by a rule use v2.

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
# side B defaults to v10 with its search
rl/.venv/bin/python -m rl.eval.duel --a="--ai=v11" --deals=600
rl/.venv/bin/python -m rl.eval.duel --a="--ai=value-search:value=V.safetensors,leaf=8" --deals=600
# single nets, without search
rl/.venv/bin/python -m rl.eval.duel --a="--nn-policy=A.safetensors" --deals=1000
```

Duels are duplicate: every deal is played with both seatings. The result is
the share of matches won and the margin per match, each with its standard
error. Ship rule: the new bot wins 60–70 % against the shipped one.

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
