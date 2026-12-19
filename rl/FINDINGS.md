# Findings

What the experiments showed, so they are not repeated. Every result is a
duplicate duel on fresh deals, in matches to 1000 points (± one standard
error). Nets and bots are described in [README.md](README.md).

## What made the bot stronger

| Change | Result |
|---|---|
| All-action rollout labels instead of one-outcome Monte-Carlo labels (v4) | from about even to clearly ahead of the heuristic |
| New inputs: history (v5), claim and received cards (v8) | v8 vs v7 61 % |
| Beatability inputs, **with all old data rebuilt** (v10) | 52.4 % vs v8 without search |
| More data from worker machines (~6.5 M decisions), gate also needs ≥ 50 % vs the best | v10 iteration 10 vs v8 60–62 % without search |
| Schupf nets retrained on the current play | +3–4 pp per retrain, until v5 |
| One-on-one solver | +11.5 points per match |
| Belief-weighted worlds, search up to 12 cards | 52.5 % vs the bot before |
| v10 with schupf v5, belief search and solver | **63.7 % ± 1.4** vs v8 with its search |
| Sequential halving instead of 8 worlds x 7 actions, same 56 rollouts | 54.4 % ± 1.2 |
| Halving with the net's prior (`priorWeight` 1) | **56.0 % ± 1.1** vs the grid |
| v11: search over the whole round, rollouts finished by the value net | **60.5 % ± 1.8** vs v10 with its search |
| Belief v2 with the structured sampler | **60.1 %** vs v11 with belief v1 |
| PPO self-play pilot (`rl/ppo`): v10 as the sampled actor (T 10), `tichu_value_v1` as critic, 2 critic-only chunks then 10 PPO chunks of 1000 matches (98 k rounds, 50 min on 4 cores), actor lr 1e-5, no search | greedy actor vs v10 **54.5 % ± 1.4**, +38 ± 15 a match (the same 400 deals each time; 52.3 % after 2 chunks, 51.7 % after 6) |
| PPO run 2: on from the pilot, actor lr 5e-5, 3 epochs, critic on a quarter of each chunk; 40 chunks (~410 k rounds, 2 h) | 55.0, 55.1, 56.5, 59.0, **59.6**, 57.9, 59.1, 59.3 % every 5 chunks (± 1.4; margin up to +123 ± 15): flat from ~250 k rounds on |
| PPO tuning from run 2's plateau, ~100 k rounds each, against the plateau net: actor lr 1e-4 / temperature 5 | 51.7 % ± 1.3 / **52.3 % ± 1.1** (+34 ± 13) |
| PPO run 3: temperature 5 and lr 1e-4 together, from the T 5 branch, 13 more chunks (`tichu_q_ppo1`) | **61.2 % ± 0.9, +148 ± 10** vs v10's play net on 1000 fresh deals (run 2's plateau 59.6 % ± 0.9); 51.0 % ± 0.9 vs that plateau head to head |

The play net sits at the fixed point of its training signal (rollout policy iteration's; PPO moved past it). Gains came
from new information, from component nets retrained on the current play,
and from search at decision time.

## What did not help

- **A wider play net** (512-256-128).
- **New inputs trained on fresh data only.** The same inputs worked once
  every old cache was rebuilt with them (`data/data_upgrade.py`).
- **One-outcome Monte-Carlo labels** (4 M): worse than rollout labels at
  every evaluation.
- **One more rollout-loop iteration** on the retrained v10 net: 49.2 % ± 1.1.
- **Belief outputs as play-net inputs**: 51.3 % ± 1.1, against 52.0 % ± 1.2
  for the same extra training without them. The belief is a function of the
  same state features.
- **More search budget or larger hands with full rollouts**: 112 instead of
  56 rollouts, or 14 instead of 12 cards, did no better than 54–55 %.
- **Prior weight 2**: the same as 1.
- **A weak value net as the leaf**: RMSE 125 points gave 41.7 %. Its error
  differs per candidate, so paired worlds do not cancel it. The shipped
  net's is 76 on its own data set.
- **2+HC Odd as an overlay on the schupf net**: 43.5 %, because neither the
  play nor the belief net was trained to read it. As a parity-only variant:
  54.3 % ± 1.7, no gain over halving alone. It paid off only as the rule
  schupf together with a belief net trained on it.
- **Other call thresholds**: 49.1–50.6 % over ten settings, none better.
- **Schupf retrained on v10 play** (400 k labels): 51 %, not adopted.
- **Also without gain**: stakes-weighted label sampling, out-of-turn bombs,
  more worlds per label, three-player exact solving, lead rollouts, a
  Tichu rule before the schupf.

Gates: a single opponent is too noisy for steps of about 1 pp, and a panel
alone promoted nets that lost 48–49 % to their predecessor. The loop
therefore uses a panel and also asks for ≥ 50 % against the best.

## Worth knowing

- **Label noise.** Labels of one round share the deal and correlate (+0.4 to
  +0.5). Hold out whole matches and spread labels over many deals.
- **Where v10 gained.** One move at a time it is no better than v8
  (+0.07 ± 0.77). Its edge is coherent play over several moves: more
  first-outs, fewer double losses, better call success at the same rate.
- **Calls.** On exact counterfactual labels the heuristic is worth +1.8
  points for Grand Tichu and +3.8 for Tichu at the first card. Its marginal
  Tichu calls lose 13.5 points each; calling before the schupf is negative.
- **Perfect one-on-one play** is the minimax value of the two-player game.
  Going out can be worse than passing, as a trick with the Phoenix costs 25.

## tichuengine.com, for comparison

From its About page: policy, value and recurrent belief nets trained
together on about 9 M self-play games (Gumbel AlphaZero style), about 20
sampled layouts per decision with a search tree for each, and sequential
halving over the shared root. We took over halving with a prior, value-net
leaves, belief structure heads with a matching sampler, and the 2+HC Odd
pass. The rule schupf's opponent cards follow Aaron Fuegi's order:
of the two cards, the one farther right in 3 5 7 9 J K A Q 10 8 6 4 2 goes
right, a split pair by suit (Red, Green, Blue, Black: the later right).

## Not tried yet

- Tichu and Grand Tichu calls decided by search.
- Expert iteration: the play net on the value net's trunk, trained on the
  search's values (`play/play_train.py` is ready).
- A search tree per world (depth > 1).
