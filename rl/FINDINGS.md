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
| Learned Tichu and Grand Tichu calls (`--call-actor`, `--grand-actor`) with the match-winning reward (`--reward=match`) | ppo1's play with them vs ppo1 with the heuristic's calls: **54.6–55.1 % ± 0.3** on 10 000 fresh deals; all the gain of the runs before run 4 came from the calls |
| PPO run 4 (`tichu_q_ppo2`): no entropy bonus, lambda 0.5, match reward, learned calls, 40 chunks of 2000 matches from a net level with ppo1 (49.4 %) | play net alone vs ppo1: 51.0, 52.6, 52.6, 53.7, 52.9, 53.6, 53.8, 54.2 % every 5 chunks (± 0.4); chunk 40 **54.6 % ± 0.3, +61 ± 3** on 10 000 fresh deals, with its calls **59.7 % ± 0.3, +93 ± 4**; vs v10's play net **63.2 % ± 0.3**, with the calls **67.2 % ± 0.3** |
| v12: ppo2 play net, schupf net and call actors copied from TichuBot, v11's search with a standardised prior | vs TichuBot `ppo_r4_2800` 52.5 % ± 2.2, +45 ± 28 (v11: 38.5 %, -171 on the same deals); vs Dave Orr 69.0 % ± 2.1, +282 ± 28 (200 deals x 2 each) |
| Tichu call decided by playing 64 belief worlds out with and without it, mixed with the call actor (`callWorlds`) | offline +3.6 ± 0.5 points per decision (20 033, cross-fitted); vs the actor alone 49.2 % ± 1.7, -19 ± 20 (200 deals), then **53.2 % ± 1.3, +56 ± 14** (400 fresh deals): about +31 ± 11 in all |
| Belief v3: retrained on games with the schupf net (v2, trained on the rule schupf, was worse than uniform there: 1.054 vs 0.945 nats; v3 0.829) | v12 with it vs v12 with v2 **58.1 % ± 1.5, +130 ± 18** (400 deals x 2) |
| With good worlds the search pays more: belief v4 (0.818 nats), 112 rollouts instead of 56, prior weight 4 instead of 8 | together vs v12 with v3 **53.4 % ± 1.4, +56 ± 16** (400 fresh deals x 2); before, alone on 200 deals: 112 rollouts 54.0 % ± 2.1, prior weight 4 52.8 % ± 1.6 |
| v12 at its strongest (simulated Tichu call, belief v4, 112 rollouts), fresh deals | vs TichuBot `ppo_r4_2800` **62.9 % ± 1.4, +210 ± 17** (400 deals x 2); vs Dave Orr **80.5 % ± 1.9, +474 ± 25**; vs v11 **76.0 % ± 1.9, +427 ± 27** (200 x 2 each) |
| Belief v5 candidate: a transformer that also reads the round's moves (1.29 M parameters, 7 passes over fresh self-play games; not shipped; the net of commit fc40256, the file since then is the small one below) | held out **0.780** nats per unseen card, v4 0.817 (an MLP on the same rows 0.826, v4 trained on 0.816); v12 with it vs with v4, both with play net ppo3: **53.3 % ± 0.8, +61 ± 10** (1200 fresh deals x 2). After 3 passes, at 0.798 and with the old play net: 51.3 % ± 0.7, +24 ± 10 |
| Belief v5 with a small first layer: 0.73 M parameters instead of 1.29 M (each token reads a 64-wide summary of the state, card tokens also their own cards' features by shared weights), 4 passes over other turns of the same games | held out **0.772** nats per unseen card (the large net 0.780, v4 0.817); v12 with it vs with v4, play net ppo3: **54.0 % ± 0.8, +55 ± 10** (1200 fresh deals x 2) |
| Belief v5 on the web: attention as two matrix products in SIMD (`kernels/transformer_kernel.c`), weights in float16 | Chromium on one x64 core, the whole net after 45 moves: 3.7 -> **2.4 ms** per searched move, 22 ms without the kernel (v4 0.14 ms; one batch of 56 value-net leaves about 30 ms); in the app, Watch AI, 173 ms per move (v4 171), with the CPU slowed 4x 645 ms (v4 661); the value net's leaves about 12 % faster; file 2.9 -> 1.5 MB (v4 1.5 MB) at the same loss |
| Move check (not adopted): with at most 20 cards to deal, half the worlds come from chains of card swaps, accepted by belief x (likelihood of the others' moves under the play net at 25 points)^0.5; the unknown schupf cards are guessed from the deal | held out with v12's own games 0.828 to 0.817 nats, 0.427 to 0.370 with at most 16 unseen; v12 with it vs without, both with belief v5: **53.5 % ± 0.7, +40 ± 9** (1200 fresh deals x 2), but ~1.7x the time per round; a light one (a fifth of the steps) at no extra time gave nothing: 48.5 % ± 1.1 (600 x 2) |
| Whole hands: the belief net told the true holders of a random share of the unseen cards (one more pass), then dealing card by card | true deal **0.620** nats per card vs 0.670 for independent cards fitted to the hand sizes (without the structure filter); not matched yet |
| The same after merging develop (each single, pair and triplet listed once, whatever its suits), same deals | vs TichuBot **63.6 % ± 1.4, +212 ± 18**; vs Dave Orr **76.8 % ± 1.9, +429 ± 26**; vs v11 **78.0 % ± 2.0, +463 ± 27**: no clear change |
| **v12 as shipped**: 56 rollouts and no simulated Tichu call, 10.8 ms of CPU per move (v11 9.5, the strongest v12 21.7), same deals | vs TichuBot **58.9 % ± 1.5, +156 ± 17**; vs the strongest v12 48.0 % ± 1.4, -58 ± 16 (400 x 2 each); vs v11 **74.0 % ± 2.2, +396 ± 27** (200 x 2) |
| PPO run 5 (`tichu_q_ppo3`): on from ppo2 with run 4's settings, but v12's schupf net and call actors on all seats, fixed; 40 chunks of 2000 matches, 3 h on 4 cores | without search vs ppo2 every 5 chunks: 51.2, 52.1, 53.1, 52.9, 53.6, 54.4, 54.4, **54.2 % ± 0.5, +67 ± 6** (2500 deals x 2); in v12 with its search vs v12 with ppo2 55.9 % ± 1.3, +46 ± 17, then 49.6 % ± 1.3, +5 ± 17 on 400 fresh deals: **52.8 % ± 0.9, +25 ± 12** in all (800 x 2), vs TichuBot **62.7 % ± 1.5, +184 ± 18** (400 x 2 each; with ppo2 58.9 %, +156 on the same TichuBot deals) |
| What the belief nets are worth in v12's search | v12 vs v12 dealing its worlds without one **62.3 % ± 1.5, +190 ± 20** (300 deals x 2); with the 2+HC Odd rule v4 loses to v2, which learned from that rule's games: 44.8 % ± 2.0, -56 ± 22 (200 x 2) |

The play net sits at the fixed point of its training signal (rollout policy iteration's; PPO moved past it). Gains came
from new information, from component nets retrained on the current play,
and from search at decision time.

Grand Tichu by simulation does not work: with 8 cards known, the mean advantage
over 64 random deals correlates 0.04 with the true one (Tichu: 0.29). Tuning the
Grand Tichu actor on 590 k played-out decisions: +0.3 ± 0.3 points per decision.
The value net needs no retraining for the new schupf (it sees all four hands):
slope 0.99, bias 0.7 points, RMSE 68 on the new games.

## What did not help

- **An entropy bonus of 0.05** (PPO, 25 chunks): the play net alone fell
  from 49.8 to 48.7 % ± 0.3 against ppo1. Measured on one chunk, the
  reward's gradient and the bonus's cancel (0.197 and 0.011 left, noise
  0.024), and 99 % of the reward's gradient only sharpens the policy: PPO
  had converged to the play of the sampled policy, which the greedy net
  does not play. Without the bonus the play net gained (run 4).
- **The partner's schupf signal as an input** (feature layout v10, three
  inputs: no high card kept, two kept, how many still held; always right on
  self-play deals): 49.9 % ± 0.3 head to head against the same training
  without it. The net uses it a little (50.7 % ± 0.2 against itself with it
  blanked), so the layout keeps it.
- **A wider net (1024-512-256) with a card-holder task** (`--holders`),
  widened so that it first played the same: 49.2–49.6 % for the play net
  alone over 15 chunks, as at the start. The task's loss fell (0.886 to
  0.834 nats), the play did not change.
- **All-action playout labels for PPO**: per second of self-play their
  signal is about 30 times noisier than PPO's advantages (playouts still
  play out the round with sampled moves: 120 points between the moves of a
  decision); lambda 0.5 instead of 0.95 lowers PPO's noise 2.5 times for
  free.
- **Learning the schupf** (an experiment, removed): it trades the partner's
  signal for nothing measurable; the 2+HC Odd rule stays.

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
- **The schupf net tuned on the value net's ratings** (1 M random hands,
  8 passes each, removed): +1.3 points per schupf held out by the ratings, but
  47.2 % and -35.5 ± 9.5 points per match in 1,800 duplicate deals without
  search. The gain exists only in the ratings; why they mislead was not
  examined.
- **The small play net taught by the search's values** (expert iteration,
  352 k decisions, removed): +0.30 ± 0.04 points per
  decision held out, +0.20 ± 0.06 when the rounds are played to the end, but
  50.6 % and +13.0 ± 8.2 points per match in 1,500 duplicate deals without
  search (a shorter training: 50.2 %, +4.8 ± 7.4). The held-out gain
  predicts about three times that.
- **Halving's means are no training labels as they are**: a move dropped after
  bad luck keeps that mean, so all moves but the net's own look worse than
  they are (17 points for seven equal moves). On such rows the training
  gained 0.00 ± 0.04.
- **The play net against other opponents too** (PPO on from ppo3, half of the
  matches against TichuBot's clone, ppo2 and v10, 30 chunks of 2000 matches,
  stopped): without search 50.2–50.6 % ± 0.5 against ppo3 at every step, and
  55.0–55.8 % ± 0.7 against the clone, where ppo3 has 55.3 %.
- **Grand Tichu learned from played-out rounds** (590 k decisions, a net of its
  own, not only a tuned one): +0.1 ± 1.0 points per decision.
- **Call nets trained on the chance of winning the match** (each call played out
  with and without it by v12's nets without search, 1.0 M decisions per call,
  reward from `match_value.win_table`, rounds reused at other totals). Without
  search, 2500 deals x 2 against v12's nets: Tichu 51.8 % ± 0.4, -3 ± 5; Tichu and
  Grand 53.1 % ± 0.6, -90 ± 8. With search, 1200 deals x 2 against v12: both 51.7 %
  ± 0.9, -103 ± 12; Tichu alone 50.7 % ± 0.8, -6 ± 9. Against TichuBot (400 x 2,
  v12 has 62.7 %, +184): both 63.1 %, +92; Tichu alone 60.5 %, +151. Not adopted.
  The Grand net calls 2.5 times as often and makes 49 % once a team is over 700.
  A gain without search did not carry over: test calls with search.
- **Comparing two replies in the search** (code in `b12d515`, removed): the
  first close decision before the searcher's next turn is played both ways
  and the replier leans to the better one for their team; 45 rollouts instead
  of 56 for the same time per move. 50.6 % ± 0.8, -3 ± 10 against v12 (1200 deals x 2).
- **Shorter rollouts, more of them, at v12's time per move**: 4 actions x 74
  rollouts 49.9 % ± 1.4; 2 actions x 80 rollouts 52.1 % ± 1.4 (picked as the better
  of the two), then 50.8 % ± 1.0, +9 ± 12 on 800 fresh deals x 2: no worse, not better.
- **A small value net taught by `tichu_value_v1`** (dim 64, 3 layers, 4.8 M
  positions): RMSE against the results 69.3 points (v1 67.0), 18.9 against v1. It
  allows 160 rollouts of 2 actions in the time of 56 of 8, but 47.5 % ± 1.3,
  -61 ± 17 (400 deals x 2): the accuracy of the leaves is worth more than three
  times the rollouts. Train on this CPU in float32: bf16 autocast was 3 times slower.
- **The value net trained on for 3 epochs on current games** (4.6 M positions,
  TD(0.8), lr 1e-4, from `tichu_value_v1`): RMSE 66.8 -> 66.3 points, flat in the
  last epoch. 51.0 % ± 0.8, +13 ± 9 against v12 with belief v4 (1200 deals x 2): not proven.
- **The PPO critic as the search's value net** (`tichu_critic_ppo3` for
  `tichu_value_v1`): 48.4 % ± 1.4, -32 ± 17 (400 deals x 2).
- **Cutting the rollouts after 1 action instead of 8**: only a third less
  time, as the value net is the slow part; its strength was not measured.
- **Schupf retrained on v10 play** (400 k labels): 51 %, not adopted.
- **Also without gain**: stakes-weighted label sampling, out-of-turn bombs,
  more worlds per label, three-player exact solving, lead rollouts, a
  Tichu rule before the schupf.

- **A scale-free search prior** (`prior=z`, Dec 2026). The halving prior
  read as points leans on a PPO net about twice as hard as on v10 (median
  spread of the candidates' scores 29.7 against 14.3). Standardised per
  decision, against the shipped v11 (400 deals x 2 each):

  | Play net | Prior | Win rate | Margin |
  |---|---|---|---|
  | ppo1 | points, weight 1 (shipped rule) | 52.5 % ± 1.3 | +45 ± 15 |
  | ppo1 | standardised, 8 per sd | 55.0 % ± 1.4 | +68 ± 15 |
  | ppo1 | standardised, 15 per sd | 54.1 % ± 1.4 | +64 ± 16 |
  | ppo1 | standardised, 30 per sd | 54.8 % ± 1.4 | +54 ± 17 |
  | v10 | standardised, 8 per sd | 51.0 % ± 1.3 | +12 ± 14 |
  | v10 | standardised, 15 per sd | 50.2 % ± 1.3 | -3 ± 14 |
  | v10 | standardised, 30 per sd | 47.9 % ± 1.3 | -26 ± 14 |

  Head to head on new deals, ppo1 with 8 per sd against ppo1 with points:
  50.5 % ± 1.3, +12 ± 15. The prior was not what held ppo1 back; the
  standardised one is the safe default for nets of arbitrary scale, not a
  gain by itself. Not shipped.

Gates: a single opponent is too noisy for steps of about 1 pp, and a panel
alone promoted nets that lost 48–49 % to their predecessor. The loop
therefore uses a panel and also asks for ≥ 50 % against the best.

## Worth knowing

- **What is left to gain in the search** (200 deals x 2 against v12): with four
  times the rollouts (224, 3.5 times the time) **56.5 % ± 1.7, +74 ± 21**; when it
  knows every hand (cheating, a limit no belief net can reach) 92.0 % ± 1.3,
  +771 ± 22. About half the search's time is the 8 moves of each rollout, the
  other half mostly the value net.
- **Score play and calls apart.** A duel of whole bots hid for several runs
  that only the calls improved: the evaluations now also duel the play net
  alone (`vs_init_play`), on fresh deals each time (repeated deals favour
  the nets that suit them).
- **Without search against search.** Run 4 at chunk 25 with its calls, no search, against
  the shipped v11 with its search: 41.8 % ± 1.4, -202 ± 19 (400 deals).
  The same nets inside v11 (its search, belief and schupf; our play net
  and calls) against the shipped v11: **58.9 % ± 1.5, +97 ± 18** (400 deals).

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

How strong it is, second hand: ainze/tichu lost to it by 43.9 ± 5.7 points a
round, and by 13.4 ± 6.0 to its policy without search (their
`docs/notes/2026-11-14-sean-bot-gap-*`). Their notes mention an adapter by its
author, so he probably ran their bot himself. The site shows no API and needs a login.

## Other bots (Dec 2026)

- dave-orr/Tichu-ai: `best` is still `dnet2`. New training code for the chance
  of winning the match (`--objective winprob`); its `dnet4` run has no net yet.
- yDiffraction/TichuBot: nothing new since its release of 7 Dec 2026.
- ainze/tichu: four nets from 2.4 M human games and self-play, search in Rust;
  no weights published. Per round, each deal played twice: dealing the hidden
  hands with a net instead of evenly +13.1 ± 2.2, that net on 20 M instead of
  2 M positions +6.9 ± 2.0 (a wider net +0.1 ± 1.9), knowing the partner's hand
  +26.3 ± 3.6. Teaching the policy the search's choices gained nothing, as here.

## Not tried yet

- Tichu and Grand Tichu calls decided by search.
- Expert iteration: the play net on the value net's trunk, trained on the
  search's values (its trainer and Dart net were removed unused; last in commit 45b5220).
- A search tree per world, deeper than two replies.
