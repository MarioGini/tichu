"""Run the Dart headless runner: the compiled ``build/bin/headless`` when present, sharded over processes."""

from __future__ import annotations

import ctypes
import functools
import os
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
COMPILED_EXE = REPO_ROOT / "build" / "bin" / "headless"
SEED_STRIDE = 1_000_000
# The native play-net kernel (kernels/build_native.sh): ~2x faster rollouts, the same games. Always used:
# built for this machine when missing or older than its sources.
NATIVE_KERNEL = REPO_ROOT / "build" / "bin" / "libmlp_kernel.so"
KERNEL_SOURCES = (
    REPO_ROOT / "kernels" / "mlp_kernel.c",
    REPO_ROOT / "kernels" / "transformer_kernel.c",
    REPO_ROOT / "kernels" / "build_native.sh",
)


# transformer_kernel.c's MODE_AMX_BF16.
_MODE_AMX_BF16 = 1


@functools.cache
def _kernel_runs_bf16(kernel: Path) -> bool:
    """Whether the built kernel runs bf16 on this machine: asked of the kernel (``tf_supports``), as the runner does.

    The CPU's flags alone do not say it: the build may lack the AMX intrinsics, or the OS refuse the tile state.
    """
    try:
        library = ctypes.CDLL(str(kernel))
    except OSError:
        return False
    supports = library.tf_supports
    supports.argtypes = [ctypes.c_int]
    supports.restype = ctypes.c_int
    return int(supports(_MODE_AMX_BF16)) == 1


@functools.cache
def _log_precision(*, bf16: bool) -> None:
    """Say once per process which precision the transformers' products run in: bf16 changes their values a little."""
    if bf16:
        print("headless: native kernel, bf16 transformer products (TICHU_NATIVE_BF16=0: float32)", file=sys.stderr)
    else:
        print("headless: native kernel, float32 transformer products", file=sys.stderr)


@functools.cache
def ensure_native_kernel() -> Path:
    """Return the native kernel, built first (``kernels/build_native.sh``) when missing or older than its sources.

    It is built into a temporary file and renamed, so processes that build at once never load half a library.
    A failed build raises: the runner never falls back to the Dart scorer, which is ~2x slower.
    """
    newest = max(src.stat().st_mtime for src in KERNEL_SOURCES)
    if NATIVE_KERNEL.exists() and NATIVE_KERNEL.stat().st_mtime >= newest:
        return NATIVE_KERNEL
    NATIVE_KERNEL.parent.mkdir(parents=True, exist_ok=True)
    tmp = NATIVE_KERNEL.with_name(f".{NATIVE_KERNEL.name}.{os.getpid()}.tmp")
    print(f"headless: building the native kernel {NATIVE_KERNEL}", file=sys.stderr)
    result = subprocess.run(
        [str(REPO_ROOT / "kernels" / "build_native.sh")],
        cwd=str(REPO_ROOT),
        env={**os.environ, "OUT": str(tmp)},
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        tmp.unlink(missing_ok=True)
        msg = f"kernels/build_native.sh failed (a C compiler is needed):\n{result.stdout}{result.stderr}"
        raise RuntimeError(msg)
    tmp.replace(NATIVE_KERNEL)
    return NATIVE_KERNEL


def native_kernel_args() -> list[str]:
    """Return the native kernel flags: the kernel (built if need be), and bf16 products where the CPU has AMX.

    bf16 makes the value net's encoder ~2.5x faster (a v11 match ~1.25x) for an RMS 0.25 points per value.
    ``TICHU_NATIVE_BF16=0`` keeps float32.
    """
    ensure_native_kernel()
    kernel = [f"--native-kernel={NATIVE_KERNEL}"]
    bf16 = os.environ.get("TICHU_NATIVE_BF16", "1") != "0" and _kernel_runs_bf16(NATIVE_KERNEL)
    _log_precision(bf16=bf16)
    if bf16:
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
    """Return the headless argv prefix (``$TICHU_HEADLESS``, the exe or ``dart run``; the native kernel)."""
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
