# How strong is our bot?

v12 against every outside bot we can play, last measured in December 2026.
Matches to 1000 points; each deal is played twice with the sides swapped, so
luck in the cards cancels. ± is one standard error. How to repeat a match:
[README.md](README.md).

| Opponent | What it is | v12 | Deals x 2 | v12 wins | Points per match |
|---|---|---|---|---|---|
| [tichuengine.com](https://tichuengine.com) | nets and a tree search, closed source; its Grandmaster level | belief v5 | 6 games* | **loses** (0 of 6) | -442 ± 135* |
| [Tate-kwon94/tichu](https://github.com/Tate-kwon94/tichu) level 3 | self-play net and 0.95 s of search per play | whole hands | 100 | **99.5 % ± 0.5** | +939 ± 20 |
| [yDiffraction/TichuBot](https://github.com/yDiffraction/TichuBot) `ppo_r4_2800` | imitation and self-play (PPO), no search | whole hands | 400 | **67.8 % ± 1.4** | +298 ± 17 |
| [dave-orr/Tichu-ai](https://github.com/dave-orr/Tichu-ai) `dnet2` | self-play net, no search; plays on tichu.squidbox.com | belief v5 | 200 | **77.5 % ± 1.8** | +456 ± 24 |
| [rumoschilling/tichubot](https://github.com/rumoschilling/tichubot) | self-play net (36.6 M games), no search | belief v5 | 400 | **94.1 % ± 0.8** | +834 ± 15 |

"Belief v5" is v12 before it dealt whole hands (#170), which won 54.6 % ± 0.7
against it.

\* tichuengine is measured differently: both our seats play 8 deals that its
own Grandmaster bots have played, and the points are ours minus theirs on the
same cards (-55 a hand). v10 had -508 ± 127 in 11 games in November.

## Over time

| Our bot | TichuBot | Dave Orr |
|---|---|---|
| v11 | 35.8 % ± 2.3 | 48.2 % ± 2.2 |
| v12 as first shipped | 58.9 % ± 1.5 | 76.8 % ± 1.9** |
| + play net ppo3 | 62.7 % ± 1.5 | |
| + belief v5 | 65.8 % ± 1.5 | 77.5 % ± 1.8 |
| + whole hands | 67.8 % ± 1.4 | |

\** by the slower v12 before the release.

## Bots we do not play

GitHub has 311 Tichu repositories; most only count points. Of
those with a bot:

- **Playable on its website only:** [ainze/tichu](https://github.com/ainze/tichu)
  at [tichu.inzelabs.com](https://tichu.inzelabs.com/how-it-works) (2.4 M human
  games, self-play and search over 64 deals; its net is not published).
  Its version of November lost to tichuengine by 44 points a round; the one on
  the site since beats that version by 28. Probably stronger than ours. Also
  [tichu-ai.netlify.app](https://tichu-ai.netlify.app), the bot of a student
  thesis.
- **Trained, but the net is not published:**
  [yewonlee1211/tichu](https://github.com/yewonlee1211/tichu) (self-play net).
- **Search with hand-written rules, probably weaker than the bots above:**
  [kas328/Tichu](https://github.com/kas328/Tichu),
  [Kim-Jiny/tichu-online](https://github.com/Kim-Jiny/tichu-online),
  [lukaspestalozzi/Tichu](https://github.com/lukaspestalozzi/Tichu).
- **Small nets trained against rule bots:**
  [wemaxon/tichu-agent](https://github.com/wemaxon/tichu-agent),
  [NeonButrfly/tichuml](https://github.com/NeonButrfly/tichuml).

The strengths in this list are judged from their code and notes, not measured.
