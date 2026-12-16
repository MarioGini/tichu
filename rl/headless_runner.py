"""Run the Dart headless runner: the compiled ``build/bin/headless`` when present, sharded over processes."""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
COMPILED_EXE = REPO_ROOT / "build" / "bin" / "headless"
SEED_STRIDE = 1_000_000
# The native play-net kernel (native_kernel/build.sh): ~1.4x faster rollouts, the same games. Used when built.
NATIVE_KERNEL = REPO_ROOT / "build" / "bin" / "libmlp_kernel.so"


def _cpu_has_amx_bf16() -> bool:
    """Whether this CPU multiplies bf16 on AMX tiles (Linux ``/proc/cpuinfo`` flags)."""
    try:
        flags = Path("/proc/cpuinfo").read_text(encoding="ascii", errors="replace")
    except OSError:
        return False
    return " amx_bf16" in flags and " amx_tile" in flags


def native_kernel_args() -> list[str]:
    """Return the native kernel flags: the kernel when built, and its bf16 transformer products where the CPU has AMX.

    bf16 makes the value net's encoder ~2.5x faster (a v11 match ~1.25x) for an RMS 0.25 points per value.
    ``TICHU_NATIVE_BF16=0`` keeps float32.
    """
    if not NATIVE_KERNEL.exists():
        return []
    kernel = [f"--native-kernel={NATIVE_KERNEL}"]
    if os.environ.get("TICHU_NATIVE_BF16", "1") != "0" and _cpu_has_amx_bf16():
        kernel.append("--native-bf16")
    return kernel


def _ensure_dart_on_path() -> None:
    if shutil.which("dart") is not None:
        return
    candidate = Path.home() / "flutter" / "bin"
    if (candidate / "dart").exists():
        os.environ["PATH"] = str(candidate) + os.pathsep + os.environ.get("PATH", "")
        return
    msg = "'dart' not found on PATH"
    raise RuntimeError(msg)


def headless_command_prefix() -> list[str]:
    """Return the headless argv prefix (``$TICHU_HEADLESS``, the exe or ``dart run``; the native kernel if built)."""
    kernel = native_kernel_args()
    override = os.environ.get("TICHU_HEADLESS", "")
    if override:
        return [override, *kernel]
    if COMPILED_EXE.exists():
        return [str(COMPILED_EXE), *kernel]
    _ensure_dart_on_path()
    return ["dart", "run", "lib/headless/headless.dart", *kernel]


def run_headless(args: list[str]) -> subprocess.CompletedProcess[str]:
    """Invoke headless once with the given args; raise on non-zero exit."""
    cmd = headless_command_prefix() + args
    result = subprocess.run(cmd, cwd=str(REPO_ROOT), capture_output=True, text=True, check=False)
    if result.returncode != 0:
        msg = f"Headless invocation failed\ncmd: {cmd}\nstdout:\n{result.stdout}\nstderr:\n{result.stderr}"
        raise RuntimeError(msg)
    return result


def run_headless_sharded(
    *,
    base_args: list[str],
    seed: int,
    episodes: int,
    output_path: Path,
    shards: int | None = None,
) -> Path:
    """Run ``episodes`` over parallel headless shards and concatenate their JSONL output.

    Shard i gets seed ``seed + i * SEED_STRIDE`` and an episode offset (episode numbers stay unique).
    """
    if shards is None:
        shards = max(1, (os.cpu_count() or 1) - 1)
    shards = max(1, min(shards, episodes))

    per_shard = (episodes + shards - 1) // shards
    output_path = Path(output_path)
    output_path.parent.mkdir(parents=True, exist_ok=True)

    if shards == 1:
        run_headless([*base_args, f"--seed={seed}", f"--episodes={episodes}", f"--output={output_path}"])
        return output_path

    with tempfile.TemporaryDirectory(prefix="tichu_shards_") as td:
        shard_paths: list[Path] = []
        shard_futures = []
        with ThreadPoolExecutor(max_workers=shards) as pool:
            for i in range(shards):
                ep_count = min(per_shard, episodes - i * per_shard)
                if ep_count <= 0:
                    continue
                shard_seed = seed + i * SEED_STRIDE
                shard_path = Path(td) / f"shard_{i:02d}.jsonl"
                shard_paths.append(shard_path)
                shard_args = [
                    *base_args,
                    f"--seed={shard_seed}",
                    f"--episodes={ep_count}",
                    f"--episode-offset={i * per_shard}",
                    f"--output={shard_path}",
                ]
                shard_futures.append(pool.submit(run_headless, shard_args))
            # Surface the first shard error rather than silently skipping.
            for fut in as_completed(shard_futures):
                fut.result()

        # Concatenate shards in deterministic shard-index order.
        with output_path.open("wb") as out:
            for sp in shard_paths:
                with sp.open("rb") as src:
                    shutil.copyfileobj(src, out)

    return output_path
