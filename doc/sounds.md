# Sounds

Where the files in `assets/sfx/` come from.

| File | Source | License |
|---|---|---|
| `bomb.mp3` | [exp_obj_large05.wav](https://freesound.org/s/80501/) by ggctuk, Freesound 80501 | CC0 1.0 |
| `dog.mp3` | [Dog_Barking](https://freesound.org/s/396220/) by XeonsStargazer, Freesound 396220 | CC0 1.0 |
| `tichu.mp3`, `grand_tichu.mp3` | synthesized by `tool/call_sounds.py` | our own |

The two recordings were taken from the
[FSD50K](https://huggingface.co/datasets/Fhrozen/FSD50k) dataset, whose
metadata gives the license of each clip, and edited:

- **Bomb**: the rumble is extended to 5 s, with echoes of the blast at 2.4 s,
  2.7 s and 3.5 s, and the tone is equalized to get darker as it fades.
  `lib/screens/game/widgets/bomb_overlay.dart` is timed to it.
- **Dog**: five barks of the recording, cut out and arranged in groups of
  3, 1, 3, 2 and 2.

Add a line here with every new sound.
