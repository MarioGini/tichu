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
| **Whole hands** (`tichu_belief_v6`: v5 and a small head that deals the unseen cards one by one, each given the ones before; v5 still runs once per decision) | true deal **0.632** nats per card on held-out rounds (0.670 for independent cards fitted to the hand sizes, on fewer rounds); v12 with it vs with v5, same time per round, 400 fresh deals x 2 each: 55.9, 53.1 and 54.8 % ± 1.3, together **54.6 % ± 0.7, +66 ± 9** |
| **Exact passed cards** (`tichu_belief_v7`: the net sees which card I gave to whom, not only its rank; without the trick, hand shape, turn, claim and partner-signal inputs, whose loss is under 0.001 nats) and more data: 45 M rows of 1.5 M matches, 9.6 M in the new layout, then 1.7 M rows of 5,800 matches with the search | games with the search, nats per unseen card I did not pass: v6 0.816, more data 0.800, passed cards 0.786, games with the search **0.783** (on games without it 0.766 -> 0.770); v6 gave the receiver of a card 57 % of the other cards of its rank, truth 37 %; v12 with v7 vs with v6, 400 fresh deals x 2 each: 51.6, 53.4 and 51.7 % ± 1.3, together **52.2 % ± 0.7, +42 ± 9**, same time per move within the noise |
| The same after merging develop (each single, pair and triplet listed once, whatever its suits), same deals | vs TichuBot **63.6 % ± 1.4, +212 ± 18**; vs Dave Orr **76.8 % ± 1.9, +429 ± 26**; vs v11 **78.0 % ± 2.0, +463 ± 27**: no clear change |
| **v12 as shipped**: 56 rollouts and no simulated Tichu call, 10.8 ms of CPU per move (v11 9.5, the strongest v12 21.7), same deals | vs TichuBot **58.9 % ± 1.5, +156 ± 17**; vs the strongest v12 48.0 % ± 1.4, -58 ± 16 (400 x 2 each); vs v11 **74.0 % ± 2.2, +396 ± 27** (200 x 2) |
| PPO run 5 (`tichu_q_ppo3`): on from ppo2 with run 4's settings, but v12's schupf net and call actors on all seats, fixed; 40 chunks of 2000 matches, 3 h on 4 cores | without search vs ppo2 every 5 chunks: 51.2, 52.1, 53.1, 52.9, 53.6, 54.4, 54.4, **54.2 % ± 0.5, +67 ± 6** (2500 deals x 2); in v12 with its search vs v12 with ppo2 **55.9 % ± 1.3, +46 ± 17**, vs TichuBot **62.7 % ± 1.5, +184 ± 18** (400 x 2 each; with ppo2 58.9 %, +156 on the same TichuBot deals) |
| PPO run 6 (not shipped; `ppo-dec28/pool_actor_c40` in the training store): on from ppo3 with run 5's settings, a quarter of the matches against earlier actors (`--pool-share=0.25 --pool-every=5`) and the magnet (`--magnet=0.03 --magnet-every=10`); 40 chunks of 2000 matches | nets alone (`search=off`) vs ppo3 after 10, 20, 30, 40 chunks: 50.4, 51.0, 51.2, **51.9 % ± 0.2, +26 ± 3** (the same 10,000 deals x 2); in v12 with its search vs v12: 51.9 % ± 1.3, +45 ± 16 (400 x 2). The same 40 chunks without pool and magnet (`base_actor_c40`): 51.3 % ± 0.3, +18 ± 3; head to head 50.3 % ± 0.3, +4 ± 3, so most of the gain is plain further PPO. Another 40 chunks added nothing: 51.6 % after 60, 51.7 % ± 0.3, +28 ± 3 after 80 (same deals) |
| Value net v2 (`tichu_value_v2`): v1 trained on over 4.6 M and 16.7 M positions of current games without search, then 3 passes over 1.6 M positions of v12's games with its search | RMSE on games with search 62.5 -> **62.0** points, all of it from the search games but 0.2 (65.6 -> 66.5 on games without); v12 with it vs v12, both with belief v7: 51.4, 51.5, together **51.5 % ± 0.9, +22 ± 12** (800 deals x 2) |
| The search plays for the match (`MatchChance`): rollouts scored by the chance of winning the match at the totals, not by round points | v12 with it vs v12, both with belief v7: 51.2, 50.9, together **51.1 % ± 0.9, -22 ± 10** points a match (800 deals x 2); with the value net v2 too 52.8 % ± 0.9, 0 ± 11 (800 x 2) |
| What the belief nets are worth in v12's search | v12 vs v12 dealing its worlds without one **62.3 % ± 1.5, +190 ± 20** (300 deals x 2); with the 2+HC Odd rule v4 loses to v2, which learned from that rule's games: 44.8 % ± 2.0, -56 ± 22 (200 x 2) |
| Bots also choose from the straight flushes inside longer ones, straights and pair straights in which the Phoenix stands for a rank they hold, and those that spare a straight flush (`botPlays`); not a duel but the round played out by the play nets with either move, same nets | where the move changes: play net alone **+32 ± 6** points (754 moves in 59.5 k rounds), v12 with its search **+31 ± 12** (251 in 10.4 k); about +0.4 to +0.8 a round over all four seats |
| Dragon gift to the right opponent instead of the left when both hold as many cards, measured the same way | **+7.5 ± 3.2** points a gift on fresh deals (1290, about 6 in 100 rounds) |
| **Play, calls and schupf trained together by PPO** (`tichu_q_ppo4`, `tichu_call_ppo1`, `tichu_grand_ppo1`, `tichu_schupf_ppo1`), belief v8 and value v3 | vs v12 before, without search **56.1 % ± 0.3, +41 ± 4** (10,000 deals x 2), with it **55.8 % ± 0.7, +45 ± 9** (2000 x 2); steps below |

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
- **PPO with `--lam=0.95`** instead of 0.5 (40 chunks from ppo3): 49.9 % ±
  0.2, -4 ± 3 vs ppo3 (nets alone, 10,000 deals x 2).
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
- **Labels played out to the round's end** (`search_labels --leaf=none`, 8 deals; the code
  of this and the next two is removed, last in commit 52d40c4;
  271 k decisions): the net learned their noise, +0.05 ± 0.07 points per decision
  held out against +1.5 on positions it had seen. A close move's label is off by
  ±41 points; cut by the value net, 16 deals cost the same and are off by ±12.
- **Labels cut by the value net, for the same small net** (8 deals, run 6's net
  after 40 chunks, no search in play): held out +0.06 ± 0.04 points per decision
  from 274 k decisions, +0.15 ± 0.03 from 1 M (+1.12 on seen positions; picking by half
  of the deals: +1.26 ± 0.10). In 10,000 duplicate deals 50.5 % ± 0.2, +4 ± 3 points
  per match, for two hours of labels; PPO gave +26 in 40 chunks. A net of
  1024-512-256 learned less (+0.05 ± 0.02).
- **A play net that reads belief v7's view of the hidden cards** (`rl.ppo.belief_inputs`,
  removed, last in commit 52d40c4; `view-dec30` in the training store): from run 6's net after 40 chunks, 20 more
  chunks of 2000 matches with its settings. Without search against the net it started from:
  51.1 % ± 0.2, +11 ± 3 after 10 chunks, 51.1 % ± 0.2, +16 ± 3 after 20 (the same 10,000 deals
  x 2). Without the belief, 20 and 40 more chunks had added nothing. But the belief net then runs
  for every decision, in the search's rollouts too: a match with search took 56 s instead of 6
  (one deal), so it is no net for the search as it stands. A chunk took 9 minutes on 4 cores.
- **The Tichu and Grand Tichu calls trained by self-play** (not shipped; `calls-dec31` in the
  training store): from v12's call actors, the play net fixed (run 6 after 40 chunks), 20 chunks
  of 4000 matches (`--call-actor --grand-actor --epochs=0 --call-lr=3e-4`, match reward), 4
  minutes each. The actors copied from TichuBot were almost sure of every call (entropy 0.10 and
  0.014), so their logits were first divided by 2 and 3: the same greedy calls, more tries.
  Without search against v12's calls with the same play net: 51.8 % ± 0.2, +13 ± 2 after 10
  chunks, **52.0 % ± 0.2, +9 ± 3** after 20 (the same 10,000 deals x 2). They cost no time in play.
  With run 6's play net they beat v12, both without search: **53.2 % ± 0.3, +27 ± 3** (10,000 deals x 2).
  With the search, those two and the retrained belief and value nets (`latest-dec30`) vs v12:
  **53.6 % ± 0.6, +32 ± 8** (2000 fresh deals x 2, in five parts of 52.9 to 53.9 %).
- **Play, calls and schupf trained together by self-play** (shipped; `joint-dec31` in the training store):
  from the play net of run 6 after 40 chunks, the calls above and the shipped schupf net, all four
  seats always the newest version; 40 chunks of 4000 matches (`--call-actor --grand-actor
  --schupf-actor --magnet=0.03 --critic-warmup=1`), 8 to 11 minutes each. Without search against the
  nets it started from (the same 10,000 deals x 2, each ± 0.3 and ± 4 points): 50.9, 51.8, 51.9 and
  52.9 % after 10, 20, 30 and 40 chunks; the new schupf alone 50.1, 50.4, 50.0 and 50.3 %; play and
  calls with the old schupf 50.9, 51.3, 51.8 and 52.2 %. On fresh deals after 40: **52.2 % ± 0.3,
  +6 ± 4** against the start (10,000 x 2), the new schupf against the old with the new play and
  calls **51.1 % ± 0.2, +16 ± 3** (20,000 x 2), all of it against v12 **56.1 % ± 0.3, +41 ± 4**
  (10,000 x 2). The schupf only pays with the play and calls that learned next to it.
  The belief net retrained on its games (v8): held out on games with the search 0.778 -> 0.770 nats
  per card, whole hands 0.623 -> 0.621. All of it, with the value net of `latest-dec30` (v3) and the
  search, vs v12 before: **55.8 % ± 0.7, +45 ± 9** (2000 fresh deals x 2, in five parts of 53.8 to 59.9 %).
- **The critic in bf16 on a CPU without bf16 products** took twice as long as in float32
  (3,400 against 7,300 decisions a second); it now asks the CPU.
- **Belief and value nets retrained on the newest net's games** (not shipped; `latest-dec30`
  in the training store: nets and records): 6,000 matches of v12 with run 6's net after 40 chunks
  and its search, 1.7 M rows; belief v7 2 more passes (lr 1e-4) and its hand head 2, value
  v2 3 passes. Held out on 500 of these matches: belief 0.798 -> 0.780 nats per card, dealing
  whole hands 0.632 -> 0.630, value RMSE 61.5 -> 61.1 points. v12 with all three nets vs v12
  50.8 % ± 0.7, +16 ± 9 (1500 fresh deals x 2). The old nets were not out of date: as good on
  the new net's games as on ppo3's (0.785 and 0.784 nats, 67.2 and 66.8 points, no search).
- **The same 1 M labels for a net that reads the moves in order** (belief v7's encoder,
  trained further, and a head per move that corrects the play net's points; 0.86 M
  parameters, 3 passes in 2 hours, not kept): +0.04 ± 0.02 held out, the small net
  +0.12 ± 0.03 after as many. It had hardly learned the seen positions either (+0.12
  against +0.75), so it is no proof that the moves' order is worthless.
- **Cutting the rollouts after 1 action instead of 8**: only a third less
  time, as the value net is the slow part; its strength was not measured.
- **Schupf retrained on v10 play** (400 k labels): 51 %, not adopted.
- **Also without gain**: stakes-weighted label sampling, out-of-turn bombs,
  more worlds per label, three-player exact solving, lead rollouts, a
  Tichu rule before the schupf.
- **Hand-written rules against their alternatives**, played out by the play
  nets (30 k rounds): no wish -15.6 ± 1.0 points, always the highest rank
  -2.7 ± 0.9; not going out when the net would rather not -22 ± 1; going out
  before a partner who called Tichu -29 ± 6; the Dragon to the opponent with
  fewer cards -3.3 ± 0.7. The full house with the lower triplet of two pairs
  and the Phoenix: -4 ± 3, so bots are not offered it.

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

- **Score play and calls apart.** A duel of whole bots hid for several runs
  that only the calls improved: the evaluations now also duel the play net
  alone (`vs_init_play`), on fresh deals each time (repeated deals favour
  the nets that suit them).
- **Without search against search.** Run 4 at chunk 25 with its calls, no search, against
  the shipped v11 with its search: 41.8 % ± 1.4, -202 ± 19 (400 deals).
  The same nets inside v11 (its search, belief and schupf; our play net
  and calls) against the shipped v11: **58.9 % ± 1.5, +97 ± 18** (400 deals).

- **Where a PPO chunk's time goes.** On 4 cores without a GPU, 2000 matches:
  24 s to play and replay, 170 s to learn (about 90 s the critic's values of
  every decision, 50 s two actor epochs, 40 s the critic's own training).
  Faster playouts hardly shorten it.
- **2,500 deals are too few for PPO steps**, and `cards=0` is not the nets
  alone: it still solves one-on-one endgames for both sides. That way the plain
  run above looked flat (50.1 % ± 0.5). `search=off` with 10,000 deals sees
  half a point, and a match takes 19 ms instead of 150 to 300.
- **The search knows better moves than the play net**, judged with the real
  hands (`search_check`, removed, last in commit 52d40c4; 19,014 decisions of run 6's net after 40 chunks, no
  solver). It leaves the net's move at 15 to 18 % of them; points gained per
  decision: 56 rollouts **+2.8 ± 0.4**, 448 +3.3 ± 0.4, 1792 +3.7 ± 0.4, 448
  played out without the value net +4.0 ± 0.4 (+1.2 ± 0.4 over 56, paired). At about
  14, 90, 300 and 215 ms a decision, more positions buy more than deeper searches.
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
  search's values (its trainer and Dart net were removed unused; last in commit 45b5220).
- A search tree per world (depth > 1).
