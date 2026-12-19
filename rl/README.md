# RL workflow

Python (`uv` + CPU PyTorch, Linux only) trains the nets; Dart encodes every
feature and plays every game (`lib/headless/`). Artifacts are
`.safetensors`. Run everything from the repo root. Past results and
findings are in `rl/REVIEW.md`. `rl/THEORY.md` reviews the tichuengine.com
bot and lays out the plan beyond v10 (value net, halving search, match
utility), with every duel of that work.

## Setup

```bash
uv sync --project rl
# without access to download.pytorch.org (cloud sandbox):
uv venv rl/.venv
VIRTUAL_ENV=rl/.venv uv pip install "torch>=2.15.0" "numpy>=2.5.4" "safetensors>=0.8.0"

dart compile exe lib/headless/headless.dart -o build/bin/headless   # before any RL command
native_kernel/build.sh   # optional: the native play-net kernel, ~1.4x faster rollouts
```

Lint (CI job "Python lint"; every ruff rule and every ty rule, config in
`ruff.toml` / `ty.toml` at the root, no suppression comments):

```bash
uv sync --project rl --group lint
rl/.venv/bin/ruff check . && rl/.venv/bin/ruff format --check . && rl/.venv/bin/ty check
```

The Python scripts use `build/bin/headless`; set `TICHU_HEADLESS=path` to
use another binary. When `build/bin/libmlp_kernel.so` exists they pass
`--native-kernel=` to it: the play net is then scored by
`native_kernel/mlp_kernel.c` (built for the machine's CPU with
`-march=native`, so build it on each machine). It scores four moves at a
time on the widest vectors and gives bit for bit the same scores, so the
games are identical. The value / play transformers' encoder layers run on
`native_kernel/transformer_kernel.c` too (float32, AVX-512 where the CPU
has it). On CPUs with AMX (Intel Sapphire Rapids and later) the scripts
also pass `--native-bf16` (`rl/headless_runner.py`; `TICHU_NATIVE_BF16=0`
keeps float32): bf16 products on the tiles, for nets of dim a multiple of
32. On the shipped value net (one Sapphire Rapids core) the encoder takes
about 140 µs per position in float32 and 56 µs in bf16, and a v11 match
about 1.25× less time, at an RMS cost of 0.25 points per
value (max 2.7) over 20k positions. The float32 path rounds differently with
and without AVX-512, and bf16 from float32, so compare bots on one machine
with the same flags (a duel already does). `TICHU_TORCH_THREADS` limits the trainer's threads, for
example when it shares the cores with game generation.

Training on an AMD GPU (ROCm). On a Radeon 780M iGPU (`gfx1103`),
`value_train.py` takes about 33 s for 1 M positions × 8 epochs. Use a
second venv with AMD's torch build for the GPU's own architecture, and put
the user in the `render` group (`/dev/kfd`):

```bash
# the `rocm` group of rl/pyproject.toml, locked in rl/uv.lock
# (UV_PROJECT_ENVIRONMENT is relative to rl/)
UV_PROJECT_ENVIRONMENT=.venv-rocm uv sync --project rl --no-default-groups --group rocm
sudo usermod -aG render,video $USER   # then log in again (or run under `sg render -c ...`)
rl/.venv-rocm/bin/python rl/value_train.py ...
```

For another AMD GPU, change `gfx1103` in the `rocm` group to its target
(`rocminfo | grep gfx`) and run `uv lock --project rl`.

The `download.pytorch.org` ROCm wheels have no `gfx1103` kernels and need
`HSA_OVERRIDE_GFX_VERSION=11.0.0`, which runs the RX 7900's (`gfx1100`)
kernels on the 780M. That is about 1.5× faster, but it is unsupported, and
one of two runs hung the GPU.

If the kernel log (`journalctl -k`) shows `MES failed to respond to
msg=REMOVE_QUEUE` followed by a GPU reset, boot with
`amdgpu.cwsr_enable=0` or update `linux-firmware`. This is a firmware fault
on `gfx1103` and occurs with native builds too (ROCm/TheRock issues 9253
and 9285).

## The bots

| | Play net | Schupf | Search |
|---|---|---|---|
| v10 (headless `--ai=v10`) | `tichu_q_v10` (431 inputs, schema v9) | `tichu_schupf_v5`, extended candidates | halving search ≤ 12 cards (56 rollouts, net prior, `minZ` 1) with belief worlds (`tichu_belief_v2`, card by card), 1-on-1 solver |
| v11, shipped (app; headless `--ai=v11`, both built by `ShippedBots.config`) | `tichu_q_v10` | the 2+HC Odd rule (`RuleSchupfStrategy`; `--ai=v11:schupf=net`: `tichu_schupf_v5`) | the same search over the whole round, rollouts cut after 8 actions and finished by the value net `tichu_value_v1`, worlds from `tichu_belief_v2` with the structured sampler |

v11 beats v10 with its search **60.5 % ± 1.8** (+139 per match) and, on new
deals, 62.0 % ± 1.9 (+155), 200 deals x 2 each. Its value net
(`tichu_value_v1`, the rank-token transformer `rk_td`: dim 128, 4 layers,
factored head, 0.57 M parameters) was trained on the rollout results of
`outputs/value_all` (rk_all, held-out RMSE 76.2 points), then refined for
one epoch on TD(λ = 0.8) targets that the net recomputes itself (76.1):

```bash
cd rl
.venv/bin/python value_train.py --data='outputs/value_all/*.npz' \
    --output=outputs/value_td_nets/rk_td.pt --arch=transformer \
    --rank-tokens --hands-only --context --head=factored --dim=128 --layers=4 \
    --epochs=1 --lr=0.0002 --batch=1024 --val-files=20 \
    --init=outputs/value_td_nets/rk_all.pt --td-lambda=0.8 --relabels=1
# the shipped asset that --ai=v11 loads
.venv/bin/python value_export.py --net=outputs/value_td_nets/rk_td.pt \
    --output=../assets/bots/tichu_value_v1.safetensors
.venv/bin/python duel.py --a="--ai=v11" --deals=200
```

With the native kernels (above) a v11 match costs about as much as a v10
one. The app runs its search on the search workers (isolates natively, web
workers on the web), which hold the value net; on the web the net's encoder
runs on `native_kernel/transformer_kernel.c` built to wasm SIMD
(`web/transformer_kernel.wasm`, `web_kernel/build.sh`). In Chromium on 4
cores a v11 bot turn then takes 61 ms on average (v10: 39 ms), against
1.0 s with the encoder in dart2js on the page's thread.

`lib/agents/bot_config.dart` (`BotConfig`) builds every bot, in both the
app and the headless runner. The play net scores every legal play plus pass
(`NnPlaySelectionStrategy`). Hard rules stay in `SmartAiAgent`: go out when
you can, and honour the wish. The Tichu and Grand Tichu calls and the
choice of wish are heuristic (`DefaultTichuCallStrategy`). Dragon gifts go
to the solver when it applies; otherwise the heuristic picks.

The shipped nets live in `assets/bots/`: play net 431-256-128-64-1, belief
net 373-512-256-195 (who holds each unseen card, then the structure heads),
v11's value net, and schupf v5 (232 inputs; v10 and the training loop's
baseline only, not bundled with the app). Only nets of the current feature
layout run, so that folder holds just these; duels and the training loop use
them as the baseline. Earlier nets are in git history.

A net that reads another net's outputs carries that net in its file: a play
net with belief inputs (`rollout_train.py --belief-net`, `play_train.py
--belief-net`) holds its belief net under `belief.*` (`rl/qnet.py`
`embed_belief`), and Dart loads it from there (`LoadedNet.belief`,
`PlayTransformer`). It always runs with the belief it was trained with,
whatever belief the search uses. A file from before carries none and is
refused; add the belief it was trained with:

```bash
cd rl && .venv/bin/python -c "from pathlib import Path; from qnet import *; \
embed_belief(Path('old_play.safetensors'), load_belief_net(Path('belief.safetensors')))"
```

The app's search is sequential halving with the play net's prior (56
rollouts per decision; a challenger must beat the net's move by a standard
error). Against the same nets with the former 8 worlds x 7 actions grid it
wins **56.3 % ± 1.6** (+106 per match, 300 deals x 2) and, on new deals,
55.7 % ± 1.5 (+67): together about 56.0 % ± 1.1.

## Feature schema

`rl/schema/feature_spec.json` (v9) is the single source of truth. It
defines 431 inputs, 373 for the state and 58 for each action. Dart
(`lib/agents/nn/feature_encoder*.dart`) is the only encoder, and
`test/agents/feature_layout_test.dart` asserts that Dart matches the spec.
To change the schema: **edit the JSON, then the Dart encoder, then run the
Dart tests.**

State groups:

- hand, played, unseen, trick, seats, self, hand_structure;
- history: per opponent and partner, the cards played and what they passed on;
- off_turn;
- claim: the safe-finish analysis;
- received: the schupf cards received;
- passed: the cards I passed that the receiver still holds.

Action features cover:

- the type and strength of the play;
- the cards it uses and the hand it leaves;
- the claim of the hand after the play;
- beatability: how many unseen plays beat it, the share of unseen cards
  that beat it as a single, and whether the left or right opponent can
  answer.

Only nets of the current layout load; a feature change means retraining
(older training data is upgraded, see below).

## Training: rollout policy iteration

```bash
rl/.venv/bin/python rl/rollout_loop.py --out-dir=rl/outputs/v10 --iterations=6 \
  --init-policy=<net> --schupf-net=assets/bots/tichu_schupf_v5.safetensors \
  --opponent-nets="assets/bots/tichu_q_v10.safetensors;<older net>" \
  --mixed-episodes=1700 --self-episodes=500 --shards=2 \
  --gate=panel --duel-deals=600 --epochs=3 --upload-run=v10
```

How one iteration works:

1. **Labels.** `headless --rollout-rate=0.5` forks the round once for each
   legal action and plays each fork to the end with the current bots. Only
   the net sees partial information; the rollouts see every hand.
2. **Training.** `rollout_train.py` regresses the advantages, centred over
   the legal actions.
   - It trains on **all** caches and weights older iterations less
     (`--recency`, from the `itNN_` prefix).
   - It holds out whole matches.
   - It applies suit-permutation augmentation.
   - It warm-starts from the previous net.
3. **Gate.** The candidate is promoted when its mean gain over a panel of
   opponents clears `--promote-z`. The panel is the best net, the league and
   the fixed opponent nets; `--gate=panel` turns this gate on. Duels go
   through a duel cache. In the loop, `--allow-worse` is set, so the duels
   decide, not the held-out score.
4. **Restart-safe.** Every step whose output exists is skipped, so the
   loop can be killed and restarted at any time. Background jobs here are
   limited to 2 hours.

`--schupf-episodes=N` retrains the schupf net after an iteration.

Other trainers:

- `schupf_cf_train.py`: exact counterfactual schupf labels.
- `schupf_train.py`: the base trainer.
- `call_train.py`: call-value nets; `call_labels.sh` generates their labels.
- `value_data.py` / `value_train.py`: the perfect-information value net
  (state + true holders → round points of both teams, first out, double
  victory), the leaf of truncated search rollouts.
- `belief_train.py`: the belief net (state → holder probability of each
  card), trained on the same `value_data.py` rows (their `s` and `h`).

### Belief v2

`tichu_belief_v2` learns where the cards are from games in which every
player passes by the 2+HC Odd rule (the app's schupf), so it reads the
passes the way the app plays them. With `--structure` it also predicts each
other player's hand structure: a four-of-a-kind bomb, a straight-flush
bomb, and the number of high cards (the four Aces, Phoenix, Dragon; 0 to 6). The
structured sampler (`WorldSampler.structured`) deals the search's worlds to
match the per-card probabilities and rejects them by these heads.

```bash
# 200 k rule-schupf self-play matches -> 7.6 M rows (rate 0.05)
SCHUPF_ARGS=--schupf-rule rl/selfplay_records.sh rl/outputs/bv2 1 200 4
rl/.venv/bin/python rl/value_data.py --out-dir=rl/outputs/bv2/rows \
    --records='rl/outputs/bv2/records/*.games.jsonl.xz' --rate=0.05 --shards=4
# 6 epochs, one per call, each from the last (--init) with lr
# 1e-3, 7e-4, 5e-4, 3e-4, 2e-4, 1e-4
cd rl && .venv/bin/python belief_train.py --data='outputs/bv2/rows/*.npz' \
    --output=outputs/bv2/belief_v2.safetensors --epochs=1 --lr=1e-3 \
    --structure=0.5
```

Held out (nats per unseen card): uniform 0.971, v1 0.926, v2 0.815. Bombs
0.075 nats against their base rate 0.102; high cards per player within
±0.42 (RMSE). In duels against the former v11 (belief v1, rule schupf,
600 deals x 2): v2 card by card 57.4 % ± 1.1 (+107 per match), matched
58.2 % (+110), structured 60.1 % (+133). The structured sampler costs
about 10 % more time per searched decision.

### A clone of TichuBot (behaviour cloning)

A play net trained to choose what TichuBot chose in the recorded games
(`mix-v1`, its seats of tb-tb and v11-tb): a stand-in for TichuBot where
the real one cannot run, as an opponent of the rollout loop or in a
search's simulations (`v11:net=PATH`).

```bash
dart compile exe lib/headless/clone_rows_from_records.dart -o build/bin/clone_rows
xzcat run.games.jsonl.xz | build/bin/clone_rows --ai=tichubot --rate=0.1 > outputs/clone/rows/run.bin
rl/.venv/bin/python rl/clone_train.py --rows=outputs/clone/rows \
    --init-from=assets/bots/tichu_q_v10.safetensors --output=outputs/clone/tb_clone1.safetensors --epochs=3
```

From 667k rounds at rate 0.1 (1.95M decisions with at least two legal
actions; 170 short straight-flush bombs have no action of the play net):
held-out agreement with TichuBot's move 82.8 % (nll 0.531) after 3 epochs,
from v10's 68.3 %.

## Data: always the latest layout

- **Caches record `schema_version`.** On load, `rl/data_upgrade.py` pads
  missing groups and computes the ones that follow from older features
  (`UPGRADES`). Groups it cannot recover are listed in `UNRECOVERABLE` and
  reported (today: `passed` for data from before v8).
- **When you add features**, either write an upgrade function or list them
  as unrecoverable. Never train new inputs on fresh data alone: v9 stalled
  that way, and v10 took off once all the old data was rebuilt.
- **Every data run records its games** (`--record-games`): one row per round
  with the deal and every action. The caches keep `pos` (round, step). The
  loop stores `<file>.games.jsonl.xz` next to each cache and uploads both.
- **Replay** recomputes any future feature from these records:
  `lib/headless/replay_game_records.dart` replays a records file and checks
  that the features and round results are identical.

Storage is Supabase Storage: bucket `rl-training-data` (private) plus the
manifest table `rl_training_files`. Arrays are stored uncompressed inside
xz, which is about 2.3× smaller than a zipped npz. Usage is about 0.43 of
the 1 GB free tier.

```bash
rl/.venv/bin/python rl/training_data_store.py list
rl/.venv/bin/python rl/training_data_store.py upload --run=v10 rl/outputs/v10/data/*.npz
rl/.venv/bin/python rl/training_data_store.py download --run=v10 --dest=rl/outputs/v10/data
rl/.venv/bin/python rl/training_data_store.py delete --run=<run>
```

Game records are the compact form of training data: every row of every
trainer is rebuilt from them by replay. `rl/match_records.py` writes them
as JSON lines under `xz -9e`, about 115 bytes per round (a binary encoding
saves only ~17 % more and no tool reads it; many small files cost ~40 %,
so chunks hold 100 matches). Runs of records:

- `tichubot-v11`: v11 against TichuBot `ppo_r4_2800`, 4000 matches (2000
  deals x 2 seatings, deal seeds 7000000-7000099), 38 520 rounds, 6.8 MB,
  files `cNNNNN{a,b}.games.jsonl.xz` (a: v11 on the even seats).
- `mix-v1`: `<pairing>_cNNNNN{a,b}.games.jsonl.xz` of three pairings:
  `tb-tb` (TichuBot against itself, 43 000 matches, 402 637 rounds),
  `v11-tb` (v11 against TichuBot, 27 400 matches on both seatings,
  264 929 rounds), `v11-v11` (v11 against itself, 5800 matches, 61 898
  rounds); 116.5 MB, no game abandoned.

Records written before the Phoenix's rank was recorded (`tichubot-v11`,
`mix-v1`) leave it open in plays with a Phoenix: a replay reads the
higher straight or full house, and where the player had meant the lower
one a later play no longer beats it and the replay throws (11 of the 274
`mix-v1` `v11-tb` files, from that round on). Skip the rest of such a
file.

Only the secret key can access the store. In a cloud session it is a
network secret for the project host (header `apikey`).

## Evaluation

```bash
rl/.venv/bin/python rl/duel.py --a="--nn-policy=A.safetensors --endgame-search" \
    --b="--opponent-policy=assets/bots/tichu_q_v10.safetensors --opponent-schupf-net=assets/bots/tichu_schupf_v5.safetensors --opponent-schupf-extended --opponent-endgame-search" --deals=600

# side B as the app plays (halving search with the net prior):
#   --opponent-endgame-solve --opponent-endgame-belief --opponent-endgame-max-cards=12 \
#   --opponent-endgame-halving=56 --opponent-endgame-prior-weight=1 --opponent-endgame-min-z=1
```

Whole AIs (`lib/agents/tichu_ai.dart`, named in `lib/headless/ai_specs.dart`)
carry their own nets and search, so AIs on entirely different models play
each other. Side B then defaults to `--opponent-ai=v10`, the previous app bot with
its search:

```bash
# v10's nets, search over the whole round, rollouts cut after 8 actions and
# finished by a value net (rl/value_export.py: transformer, or an MLP value net)
rl/.venv/bin/python rl/duel.py --a="--ai=value-search:value=value.safetensors,leaf=8" --deals=600
```

### Play net on the value net's trunk (expert iteration)

`rl/play_transformer.py` puts a play head on the rank-token value
transformer: the same trunk, run on what the player sees (the belief net's
probabilities for the hidden cards), values every legal action in points
with one trunk pass per decision. It learns from the value-search AI's own
decisions: each candidate's mean over the halving search's worlds
(weighted by its worlds), plus the round result through the value head.

```bash
# 1. rows: the value-search AI's searched decisions (JSON lines)
build/bin/headless --ai=value-search:value=V.safetensors --opponent-ai=v10 \
    --mixed --episodes=200 --play-rows=rl/outputs/play/rows01.jsonl
# 2. train from the value net's trunk (the .pt of value_train.py)
# (--belief-net: the belief of the AI that wrote the rows; the net carries it)
rl/.venv/bin/python rl/play_train.py --data='rl/outputs/play/*.jsonl' \
    --value-net=V.pt --belief-net=assets/bots/tichu_belief_v2.safetensors \
    --output=rl/outputs/play/play.safetensors
# 3. duel: the play net chooses and is the search's prior; rollouts keep v10
rl/.venv/bin/python rl/duel.py \
    --a="--ai=value-search:value=V.safetensors,play=rl/outputs/play/play.safetensors"
```

Repeat 1–3 with the new play net in step 1. `rl/play_fixtures.py` writes
the Dart parity fixtures (`test/agents/play_transformer_test.dart`).

Duels are duplicate: every deal sequence is played once with each seating
(`--deal-seed`). The result is the share of matches won and the margin per
match, each with its standard error. Ship rule: the new bot wins 60–70 % of
duplicate matches against the shipped one.

Diagnostics:

| Script | Shows |
|---|---|
| `style_report.py` | style metrics |
| `policy_evolution.py` | nets compared on the same positions |
| `schupf_report.py` | what is passed to whom |
| `call_audit.py` | call rates and outcomes |
| `review_1v1.py` + `lib/headless/review_one_on_one.dart` | one-on-one play compared with the solver |

## Search at decision time

The drivers run the search (headless `_selectAction`, the app's
`AiTurnRunner`) through `EndgameSearcher` (`lib/agents/endgame_search.dart`),
after the bot has chosen its move.

- **Worlds.** Re-deal the unseen cards consistently with what is known.
  With `beliefWorlds` the deal is weighted by the belief net.
- **Halving (shipped).** Sequential halving over the candidate moves
  (`lib/agents/halving_search.dart`), 56 rollouts per decision:
  - every round plays each surviving move in the same new worlds, then
    keeps the better half by the sampled mean plus the net's Q
    (`priorWeight` 1);
  - the net's own move always survives, and the last pair gets the rest
    of the budget;
  - another move is played only if it beats the net's move by more than
    the margin and by one standard error of the paired difference
    (`minZ` 1).

  Each round goes to the workers, so the app keeps its parallelism.
- **Grid (former).** Play every candidate move out in 8 worlds, and
  deviate from the net's move only if another move is no worse in every
  world and better by a margin (`halvingBudget` 0).
- **Solver.** `OneOnOneSolver` (`lib/agents/endgame_solver.dart`) plays
  one-on-one endgames exactly (alpha-beta with a table of bounds), up to
  12 cards and a budget of 20000 positions, and also decides the Dragon
  gift. Among equal-point lines it takes the fewest plays of its own.
  Per decision (native, one core): about 20 ms at 10 cards, 70 ms at 12
  (worst seen 0.25 s); at 12 cards about 1 position in 6 exceeds the
  budget and falls back to the search.

Headless flags for search:

- `--endgame-search`, `--endgame-max-cards`, `--endgame-worlds`,
  `--endgame-margin`;
- `--endgame-solve`, `--solve-budget`, `--solve-max-cards`;
- `--belief-net` (the search's worlds; a play net carries its own),
  `--endgame-belief`;
- halving search (`rl/THEORY.md`): `--endgame-halving=N` (rollouts per
  decision), `--endgame-prior-weight`, `--endgame-min-z`, `--value-net`,
  `--endgame-leaf-after=N` (truncated rollouts), `--endgame-match-utility`;
- the per-team flags have an `--opponent-*` twin for the other team. The
  halving twins (`--opponent-endgame-{halving,prior-weight,min-z,leaf-after,match-utility}`)
  are off unless given; `--opponent-endgame-margin` and
  `--opponent-endgame-max-actions` override the shared values.

Other headless flags:

- `--format=summary|bc-jsonl`;
- `--rollout-rate`;
- `--schupf-net`, `--schupf-extended`;
- `--record-games`;
- `--describe`;
- `--deal-seed`.

The runner rejects unknown arguments.

Speed (Ryzen 7 7840U, 8 cores, v10 + schupf v5, 2026-11-28): one process
plays about 4 matches per second without labels and about 0.5 with
rollout labels (`--rollout-rate=0.5`, ~211 labelled decisions per match).
The native kernel makes the labelled run about 1.4× faster. The loop runs
8 processes (`--shards`); more than the physical cores adds little.
Searching makes a match 4–10× slower, so training data is generated
without search.
