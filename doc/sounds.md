# Sounds

Where the files in `assets/sfx/` come from.

| File | Source | License |
|---|---|---|
| `bomb.mp3` | [Blast1](https://freesound.org/people/SamsterBirdies/sounds/371123/) by SamsterBirdies and [Explosion001.wav](https://freesound.org/people/klangfabrik/sounds/210613/) by klangfabrik, Freesound 371123 and 210613 | CC0 1.0 |
| `dog.mp3` | [Dog_Barking](https://freesound.org/people/Alienoid.txt/sounds/396220/) by Alienoid.txt (formerly XeonsStargazer), Freesound 396220 | CC0 1.0 |
| `tichu.mp3`, `grand_tichu.mp3` | synthesized by `tool/call_sounds.py` | our own |

The Freesound pages showed Creative Commons 0 on 30 December 2026. The clips
were taken from the
[FSD50K](https://huggingface.co/datasets/Fhrozen/FSD50k) dataset and edited:

- **Bomb**: the two blasts are layered, the rumble is extended to 5 s, with
  echoes of the blast at 2.4 s, 2.7 s and 3.5 s, and the tone is equalized to
  get darker as it fades.
  `lib/screens/game/widgets/bomb_overlay.dart` is timed to it.
- **Dog**: five barks of the recording, cut out and arranged in groups of
  3, 1, 3, 2 and 2.

Add a line here with every new sound, after checking the license on its own
page: a dataset may still list sounds since deleted at the source.
