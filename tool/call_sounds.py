"""Synthesizes the sounds of the Tichu and Grand Tichu calls (needs ffmpeg).

    rl/.venv/bin/python -m tool.call_sounds <output folder>

Writes <style>_tichu.mp3 and <style>_grand.mp3 for every style. The app plays
the "taiko" ones, as assets/sfx/tichu.mp3 and assets/sfx/grand_tichu.mp3.
"""

import subprocess
import sys
from pathlib import Path

import numpy as np
import numpy.typing as npt

type Samples = npt.NDArray[np.float64]
# Start in seconds, volume, sound.
type Hit = tuple[float, float, Samples]

RATE = 44100
PEAK = 0.89
_rng = np.random.default_rng(7)


def _floats(values: npt.ArrayLike) -> Samples:
    return np.asarray(values, dtype=np.float64)


def _time(seconds: float) -> Samples:
    return np.arange(int(RATE * seconds), dtype=np.float64) / RATE


def _noise(seconds: float, low: float, high: float) -> Samples:
    """Noise between two frequencies, at peak 1."""
    size = _time(seconds).size
    spectrum = np.fft.rfft(_rng.normal(size=size))
    frequency = np.fft.rfftfreq(size, 1 / RATE)
    spectrum[(frequency < low) | (frequency > high)] = 0
    noise = np.fft.irfft(spectrum, size)
    return _floats(noise / np.abs(noise).max())


def drum(pitch: float, ring: float) -> Samples:
    """Build a barrel drum hit: the modes of a round skin, falling in pitch, and the stick.

    The upper modes and the saturation carry it on phone speakers, which
    play nothing of the fundamental.
    """
    t = _time(ring * 4)
    sweep = t + 0.35 * 0.03 * (1 - np.exp(-t / 0.03))
    skin = np.zeros_like(t)
    for ratio, volume, decay in ((1, 1, 1), (1.59, 0.6, 0.55), (2.14, 0.4, 0.4), (2.65, 0.25, 0.3), (3.6, 0.15, 0.2)):
        skin += volume * np.sin(2 * np.pi * pitch * ratio * sweep) * np.exp(-t / (ring * decay))
    stick = _noise(ring * 4, 300, 3500) * np.exp(-t / 0.012)
    return _floats(np.tanh(1.8 * skin + 0.9 * stick))


def gong(pitch: float, ring: float, bend: float = 0) -> Samples:
    """Build a gong: many inharmonic partials, the high ones swelling after the hit; [bend] glides the pitch."""
    t = _time(ring * 2.5)
    glide = t + bend * (t - 0.25 * (1 - np.exp(-t / 0.25)))
    sound = np.zeros_like(t)
    for ratio in np.concatenate(([1, 1.48, 2.02], _rng.uniform(2.2, 14, 45))):
        swell = 1 - np.exp(-t / (0.004 + 0.012 * ratio))
        decay = np.exp(-t * (0.6 + 0.16 * ratio) / ring)
        phase = _rng.uniform(0, 2 * np.pi)
        sound += np.sin(2 * np.pi * pitch * ratio * glide + phase) * swell * decay / ratio**0.7
    return _floats(sound / np.abs(sound).max())


def cymbals() -> Samples:
    """Build a short crash of a pair of hand cymbals."""
    t = _time(0.7)
    return _floats(_noise(0.7, 2500, 12000) * np.exp(-t / 0.12))


def mix(hits: list[Hit]) -> Samples:
    """Lay the hits over each other, fade the end out and level the peak."""
    total = np.zeros(max(int(start * RATE) + sound.size for start, _, sound in hits))
    for start, volume, sound in hits:
        first = int(start * RATE)
        total[first : first + sound.size] += volume * sound
    fade = int(0.15 * RATE)
    total[-fade:] *= np.linspace(1, 0, fade)
    total = np.tanh(1.2 * total)
    return _floats(total * PEAK / np.abs(total).max())


def _roll(start: float, count: int, first_gap: float, last_gap: float) -> tuple[float, list[Hit]]:
    """Build a drum roll getting faster and louder; also returns when it ends."""
    hits: list[Hit] = []
    for step in np.linspace(0, 1, count):
        hits.append((start, 0.3 + 0.4 * step, drum(118 + 6 * (len(hits) % 2), 0.12)))
        start += first_gap + (last_gap - first_gap) * step
    return start, hits


def sounds() -> dict[str, Samples]:
    """Return every sound by file name."""
    roll_end, roll = _roll(0, 11, 0.17, 0.065)
    lion = [(beat, 0.8, drum(170, 0.12)) for beat in (0, 0.15, 0.3, 0.6)]
    return {
        # Don, don, DON on a big drum; the Grand rolls up to a hit with a gong.
        "taiko_tichu": mix([(0, 0.6, drum(120, 0.16)), (0.2, 0.6, drum(120, 0.16)), (0.48, 1, drum(88, 0.38))]),
        "taiko_grand": mix(
            [
                *roll,
                (roll_end + 0.05, 1.1, drum(80, 0.5)),
                (roll_end + 0.05, 0.7, gong(105, 1.3)),
            ]
        ),
        # One gong: a small, rising one as in the Chinese opera, or a deep one.
        "gong_tichu": mix([(0, 1, gong(330, 0.7, bend=0.12))]),
        "gong_grand": mix([(0, 0.6, drum(80, 0.3)), (0, 1, gong(98, 1.7))]),
        # Lion dance: a quick higher drum with hand cymbals.
        "lion_tichu": mix([*lion, (0.3, 0.4, cymbals()), (0.6, 0.6, cymbals())]),
        "lion_grand": mix(
            [
                *lion,
                *((start + 0.9, volume, sound) for start, volume, sound in lion),
                *((beat, 0.5, cymbals()) for beat in (0.3, 0.6, 1.2, 1.5)),
                (1.85, 1, drum(100, 0.4)),
                (1.85, 0.7, cymbals()),
                (1.85, 0.6, gong(330, 0.8, bend=0.12)),
            ]
        ),
    }


def main() -> None:
    """Write the sounds as MP3 files."""
    folder = Path(sys.argv[1])
    folder.mkdir(parents=True, exist_ok=True)
    for name, samples in sounds().items():
        encode = f"ffmpeg -loglevel error -y -f s16le -ar {RATE} -ac 1 -i - -b:a 128k".split()
        pcm = (samples * 32767).astype("<i2").tobytes()
        subprocess.run([*encode, str(folder / f"{name}.mp3")], input=pcm, check=True)
        print(f"{name}: {samples.size / RATE:.1f} s")


if __name__ == "__main__":
    main()
