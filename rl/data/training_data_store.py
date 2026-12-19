#!/usr/bin/env python3
"""Keep rollout training data in Supabase Storage (bucket ``rl-training-data``, table ``rl_training_files``).

Files are stored xz-compressed, split above 50 MB. Needs the secret key (SUPABASE_SECRET_KEY):

  rl/.venv/bin/python -m rl.data.training_data_store upload --run=v7 rl/outputs/v7/data/*.npz
  rl/.venv/bin/python -m rl.data.training_data_store list [--run=v7]
  rl/.venv/bin/python -m rl.data.training_data_store download --run=v7 --dest=rl/outputs/v7/data
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import lzma
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path
from typing import Any

import numpy as np

DEFAULT_URL = "https://fujbfizzxdxufetszvbe.supabase.co"
BUCKET = "rl-training-data"
TABLE = "rl_training_files"
PART_BYTES = 48 * 1024 * 1024  # free plan: 50 MB per uploaded object
MANIFEST_PAGE = 1000  # the REST API's row limit per response


def _base() -> str:
    return os.environ.get("SUPABASE_URL", DEFAULT_URL).rstrip("/")


def _headers(extra: dict[str, str] | None = None) -> dict[str, str]:
    h: dict[str, str] = {}
    h.update(extra or {})
    key = os.environ.get("SUPABASE_SECRET_KEY") or os.environ.get("SUPABASE_SERVICE_ROLE_KEY", "")
    if key:
        h["apikey"] = key
        if key.startswith("eyJ"):  # legacy JWT keys also go in Authorization
            h["Authorization"] = f"Bearer {key}"
    return h


def _request(method: str, url: str, body: bytes | None = None, headers: dict[str, str] | None = None) -> bytes:
    if urllib.parse.urlsplit(url).scheme not in {"https", "http"}:
        msg = f"not an http(s) URL: {url}"
        raise ValueError(msg)
    req = urllib.request.Request(url, data=body, method=method, headers=_headers(headers))
    try:
        with urllib.request.urlopen(req, timeout=600) as r:
            return bytes(r.read())
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", "replace")[:500]
        msg = f"{method} {url}: HTTP {e.code} {detail}"
        raise RuntimeError(msg) from None


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _object_url(path: str) -> str:
    return f"{_base()}/storage/v1/object/{BUCKET}/{urllib.parse.quote(path)}"


def manifest(run: str = "") -> list[dict[str, Any]]:
    """Return the manifest rows (of ``run``, or all)."""
    q = "select=*&order=run.asc,iteration.asc,path.asc"
    if run:
        q += f"&run=eq.{urllib.parse.quote(run)}"
    # The API answers at most MANIFEST_PAGE rows per request: page through.
    rows: list[dict[str, Any]] = []
    while True:
        page = json.loads(_request("GET", f"{_base()}/rest/v1/{TABLE}?{q}&limit={MANIFEST_PAGE}&offset={len(rows)}"))
        rows += page
        if len(page) < MANIFEST_PAGE:
            return rows


def _npz_counts(path: Path) -> tuple[int, int]:
    try:
        with np.load(path) as d:
            starts = d["starts"]
            return int(starts.size - 1), int(starts[-1])
    except OSError, ValueError, EOFError, KeyError, IndexError, zipfile.BadZipFile:
        # not a readable npz cache: counts unknown
        return 0, 0


def upload_file(
    path: Path,
    *,
    run: str,
    policy: Path | None = None,
    skip_existing: bool = True,
    xz: bool = True,
) -> bool:
    """Upload one file (xz, chunked if needed) and upsert its manifest row; False if already stored."""
    original = path.read_bytes()
    xz = xz and not path.name.endswith((".gz", ".xz"))  # already compressed
    digest = _sha256(original)
    obj = f"{run}/{path.name}"
    old = json.loads(_request("GET", f"{_base()}/rest/v1/{TABLE}?select=sha256,meta&path=eq.{urllib.parse.quote(obj)}"))
    if (
        skip_existing
        and old
        and digest
        in {
            old[0]["sha256"],
            (old[0].get("meta") or {}).get("file_sha256"),
        }
        and ((old[0].get("meta") or {}).get("codec") == ("xz" if xz else None))
    ):
        return False
    if old:  # replacing: remove the old pieces first (their count may differ)
        n_old = int((old[0].get("meta") or {}).get("parts", 1))
        _request(
            "DELETE",
            f"{_base()}/storage/v1/object/{BUCKET}",
            json.dumps({"prefixes": [obj] if n_old == 1 else [f"{obj}.part{i:02d}" for i in range(n_old)]}).encode(),
            {"Content-Type": "application/json"},
        )
    file_digest = digest
    if xz and path.suffix == ".npz":
        # xz cannot shrink zlib: store the arrays uncompressed under xz (~2.3x smaller).
        buf = io.BytesIO()
        with np.load(path) as d:
            np.savez(buf, **{k: d[k] for k in d.files})
        original = buf.getvalue()
        digest = _sha256(original)
    data = lzma.compress(original, preset=6) if xz else original
    parts = [data[i : i + PART_BYTES] for i in range(0, len(data), PART_BYTES)] or [b""]
    names = [obj] if len(parts) == 1 else [f"{obj}.part{i:02d}" for i in range(len(parts))]
    for name, chunk in zip(names, parts, strict=True):
        _request(
            "POST",
            _object_url(name),
            chunk,
            {"Content-Type": "application/octet-stream", "x-upsert": "true"},
        )
    m = re.match(r"it(\d+)_(.+)\.npz$", path.name)
    decisions, rows_n = _npz_counts(path)
    row = {
        "path": obj,
        "run": run,
        "iteration": int(m.group(1)) if m else None,
        "kind": m.group(2) if m else path.stem,
        "decisions": decisions,
        "rows": rows_n,
        "bytes": len(data),
        "sha256": digest,
        "policy_sha256": _sha256(policy.read_bytes()) if policy and policy.exists() else None,
        "meta": {
            **({"parts": len(names)} if len(names) > 1 else {}),
            **({"codec": "xz", "original_bytes": len(original), "file_sha256": file_digest} if xz else {}),
        },
    }
    _request(
        "POST",
        f"{_base()}/rest/v1/{TABLE}",
        json.dumps(row).encode(),
        {"Content-Type": "application/json", "Prefer": "resolution=merge-duplicates,return=minimal"},
    )
    print(
        f"   uploaded {obj} ({len(data) / 1e6:.1f} MB stored, {len(original) / 1e6:.1f} MB original, "
        f"{decisions} decisions)",
        flush=True,
    )
    return True


def _delete_objects(rows: list[dict[str, Any]]) -> int:
    """Delete the stored objects (all parts) of manifest rows; return how many."""
    names = []
    for r in rows:
        parts = int((r.get("meta") or {}).get("parts", 1))
        names += [r["path"]] if parts == 1 else [f"{r['path']}.part{i:02d}" for i in range(parts)]
    for i in range(0, len(names), 100):
        _request(
            "DELETE",
            f"{_base()}/storage/v1/object/{BUCKET}",
            json.dumps({"prefixes": names[i : i + 100]}).encode(),
            {"Content-Type": "application/json"},
        )
    return len(names)


def delete_run(run: str) -> int:
    """Delete every object and manifest row of ``run``; return the number of files."""
    rows = manifest(run)
    objects = _delete_objects(rows)
    _request("DELETE", f"{_base()}/rest/v1/{TABLE}?run=eq.{urllib.parse.quote(run)}")
    print(f"deleted run {run}: {len(rows)} files ({objects} objects)")
    return len(rows)


def delete_files(rows: list[dict[str, Any]]) -> None:
    """Delete the objects and manifest rows of ``rows`` (from :func:`manifest`)."""
    _delete_objects(rows)
    for r in rows:
        _request("DELETE", f"{_base()}/rest/v1/{TABLE}?path=eq.{urllib.parse.quote(r['path'])}")


def download(run: str, dest: Path, *, overwrite: bool = False, refresh: bool = False) -> list[Path]:
    """Download ``run``'s files into ``dest``, keeping existing ones (``refresh``: re-fetch changed non-npz files)."""
    dest.mkdir(parents=True, exist_ok=True)
    out = []
    for row in manifest(run):
        target = dest / Path(row["path"]).name
        out.append(target)
        if (
            target.exists()
            and not overwrite
            and (
                ((row.get("meta") or {}).get("codec") == "xz" and not (refresh and target.suffix != ".npz"))
                or _sha256(target.read_bytes()) == row["sha256"]
            )
        ):
            continue
        n = int((row.get("meta") or {}).get("parts", 1))
        names = [row["path"]] if n == 1 else [f"{row['path']}.part{i:02d}" for i in range(n)]
        data = b"".join(_request("GET", _object_url(name)) for name in names)
        meta = row.get("meta") or {}
        if meta.get("codec") == "xz":
            data = lzma.decompress(data)
        if _sha256(data) != row["sha256"]:
            msg = f"checksum mismatch for {row['path']}"
            raise RuntimeError(msg)
        tmp = target.with_suffix(target.suffix + ".tmp")
        if meta.get("codec") == "xz" and target.suffix == ".npz":
            with np.load(io.BytesIO(data)) as d, tmp.open("wb") as fh:
                np.savez_compressed(fh, **{k: d[k] for k in d.files})
        else:
            tmp.write_bytes(data)
        tmp.rename(target)
        print(f"   downloaded {target} ({len(data) / 1e6:.1f} MB)", flush=True)
    return out


def main() -> None:
    """Run the upload / list / delete / download command."""
    p = argparse.ArgumentParser(description="RL training data in Supabase Storage")
    sub = p.add_subparsers(dest="cmd", required=True)
    up = sub.add_parser("upload")
    up.add_argument("--run", required=True)
    up.add_argument("--policy", default="", help="play net that generated the data (checksum only)")
    up.add_argument("--force", action="store_true", help="re-upload identical files")
    up.add_argument("files", nargs="+")
    ls = sub.add_parser("list")
    ls.add_argument("--run", default="")
    rm = sub.add_parser("delete", help="delete every file of a run")
    rm.add_argument("--run", required=True)
    dl = sub.add_parser("download")
    dl.add_argument("--run", required=True)
    dl.add_argument("--dest", required=True)
    dl.add_argument("--overwrite", action="store_true")
    args = p.parse_args()

    if args.cmd == "upload":
        policy = Path(args.policy) if args.policy else None
        for f in args.files:
            if not upload_file(Path(f), run=args.run, policy=policy, skip_existing=not args.force):
                print(f"   {f}: already stored", flush=True)
    elif args.cmd == "delete":
        delete_run(args.run)
    elif args.cmd == "list":
        rows = manifest(args.run)
        total = sum(r["bytes"] for r in rows)
        for r in rows:
            print(f"{r['path']:40s} it={r['iteration']!s:>3} {r['decisions']:8d} dec {r['bytes'] / 1e6:7.1f} MB")
        print(f"{len(rows)} files, {total / 1e6:.1f} MB (free plan: 1000 MB)")
    else:
        download(args.run, Path(args.dest), overwrite=args.overwrite)


if __name__ == "__main__":
    sys.exit(main())
