# How strong is our bot?

v12 against every outside bot we can play, last measured on 1 January 2027.
Matches to 1000 points; each deal is played twice with the sides swapped, so
luck in the cards cancels. ± is one standard error. How to repeat a match:
[README.md](README.md).

| Opponent | What it is | v12 | Deals x 2 | v12 wins | Points per match |
|---|---|---|---|---|---|
| [tichuengine.com](https://tichuengine.com) | nets and a tree search, closed source; its Grandmaster level | belief v5 | 6 games* | **loses** (0 of 6) | -442 ± 135* |
| [Tate-kwon94/tichu](https://github.com/Tate-kwon94/tichu) level 3 | self-play net and 0.95 s of search per play | whole hands | 100 | **99.5 % ± 0.5** | +939 ± 20 |
| same bot, level 6 | its strongest, 3.8 s of search per play | joint nets | 8 | **16 of 16** | +802 ± 106 |
| [yDiffraction/TichuBot](https://github.com/yDiffraction/TichuBot) `ppo_r4_2800` | imitation and self-play (PPO), no search | joint nets | 400 | **73.4 % ± 1.4** | +308 ± 21 |
| [dave-orr/Tichu-ai](https://github.com/dave-orr/Tichu-ai) `dnet4` | one self-play net of 5.4 M weights, no search; on tichu.squidbox.com since 31 December | joint nets | 899 | **54.7 % ± 1.1** | +106 ± 16 |
| same bot, `dnet2` | its net until then | belief v5 | 200 | **77.5 % ± 1.8** | +456 ± 24 |
| [rumoschilling/tichubot](https://github.com/rumoschilling/tichubot) | self-play net (36.6 M games), no search | joint nets | 100 | **95.5 % ± 1.4** | +824 ± 28 |

"Belief v5" is v12 before it dealt whole hands (#170), which won 54.6 % ± 0.7
against it. "Joint nets" are the play, call and passing nets trained together.

\* tichuengine is measured differently: both our seats play 8 deals that its
own Grandmaster bots have played, and the points are ours minus theirs on the
same cards (-55 a hand). v10 had -508 ± 127 in 11 games in November.

## Against dnet4

| Our bot | Wins | Points per match | Deals x 2 |
|---|---|---|---|
| Old nets, no search | 33.4 % ± 1.5 | -157 ± 22 | 400 |
| Joint nets, no search | 35.7 % ± 1.6 | -189 ± 24 | 399 |
| Old nets, search as in the app | 52.2 % ± 1.9 | +125 ± 27 | 299 |
| Joint nets, search as in the app (56 rollouts) | 54.7 % ± 1.1 | +106 ± 16 | 899 |
| Joint nets, 224 rollouts | **59.4 % ± 1.8** | +182 ± 27 | 299 |

The joint nets beat the old ones 56 % of the time, but gain nothing clear
here. Without search we lose 21 ± 5 points a round (2,208 rounds), 9 on the
calls and 12 on the cards:

| Per round, each side | Joint nets | dnet4 |
|---|---|---|
| Goes out first | 47.1 % | 52.9 % |
| Double win | 10.0 % | 13.9 % |
| Grand Tichu calls, made | 0.32, 55 % | 0.20, 62 % |
| Tichu calls, made | 0.23, 65 % | 0.30, 72 % |

One decision on one thread of a shared x64 core: dnet4 4.5 ms per play and
13 ms per pass.

## Over time

| Our bot | TichuBot | Dave Orr |
|---|---|---|
| v11 | 35.8 % ± 2.3 | 48.2 % ± 2.2 |
| v12 as first shipped | 58.9 % ± 1.5 | 76.8 % ± 1.9** |
| + play net ppo3 | 62.7 % ± 1.5 | |
| + belief v5 | 65.8 % ± 1.5 | 77.5 % ± 1.8 |
| + whole hands | 67.8 % ± 1.4 | |
| + joint nets | 73.4 % ± 1.4 | 54.7 % ± 1.1 (`dnet4`) |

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
