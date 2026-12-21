#!/usr/bin/env python3
"""Shared skip/overwrite rules and concurrent day execution for downloads."""
from __future__ import annotations

import os
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
from typing import Callable, Iterable, Sequence, TypeVar

DEFAULT_DOWNLOAD_JOBS = 4
T = TypeVar("T")
R = TypeVar("R")


def resolve_jobs(cli_jobs: int | None) -> int:
    """Return worker count. CLI wins over IHT_DOWNLOAD_JOBS, then the default."""
    if cli_jobs is None:
        raw = os.environ.get("IHT_DOWNLOAD_JOBS", str(DEFAULT_DOWNLOAD_JOBS))
        try:
            jobs = int(raw)
        except ValueError as exc:
            raise ValueError(f"IHT_DOWNLOAD_JOBS must be an integer, got {raw!r}") from exc
    else:
        jobs = int(cli_jobs)
    if jobs < 1:
        raise ValueError(f"download jobs must be >= 1, got {jobs}")
    return jobs


def grib_valid(path: str | Path) -> bool:
    path = Path(path)
    if not (path.is_file() and path.stat().st_size > 1000):
        return False
    try:
        with path.open("rb") as fh:
            return fh.read(4) == b"GRIB"
    except OSError:
        return False


def era5_parts_to_fetch(
    part1: str | Path,
    part2: str | Path,
    *,
    overwrite: bool,
) -> list[Path]:
    """Default: skip valid GRIB parts. --overwrite fetches both parts."""
    paths = [Path(part1), Path(part2)]
    if overwrite:
        return paths
    return [path for path in paths if not grib_valid(path)]


def glorys_should_fetch(path: str | Path, *, overwrite: bool, valid: bool) -> bool:
    """Default: skip a valid NetCDF. --overwrite always fetches."""
    del path
    if overwrite:
        return True
    return not valid


def map_days(days: Sequence[T], worker: Callable[[T], R], jobs: int) -> list[R]:
    """Run one worker per day. jobs=1 stays serial; jobs>1 uses a thread pool."""
    jobs = resolve_jobs(jobs)
    if not days:
        return []
    if jobs == 1 or len(days) == 1:
        return [worker(day) for day in days]

    results: dict[int, R] = {}
    errors: list[BaseException] = []
    with ThreadPoolExecutor(max_workers=min(jobs, len(days))) as pool:
        future_map = {pool.submit(worker, day): idx for idx, day in enumerate(days)}
        for future in as_completed(future_map):
            idx = future_map[future]
            try:
                results[idx] = future.result()
            except BaseException as exc:  # noqa: BLE001 — surface the first download failure
                errors.append(exc)
    if errors:
        raise errors[0]
    return [results[idx] for idx in range(len(days))]


def date_range_yyyymmdd(start, end) -> Iterable:
    from datetime import timedelta

    current = start
    while current <= end:
        yield current
        current += timedelta(days=1)
