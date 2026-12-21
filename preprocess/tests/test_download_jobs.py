#!/usr/bin/env python3
"""Tests for download skip/overwrite defaults and concurrent day workers."""
from __future__ import annotations

import os
import sys
import threading
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))


class ResolveJobsTests(unittest.TestCase):
    def test_default_jobs_are_concurrent(self) -> None:
        from download_jobs import DEFAULT_DOWNLOAD_JOBS, resolve_jobs

        self.assertGreaterEqual(DEFAULT_DOWNLOAD_JOBS, 2)
        self.assertEqual(resolve_jobs(None), DEFAULT_DOWNLOAD_JOBS)

    def test_cli_jobs_override_env(self) -> None:
        from download_jobs import resolve_jobs

        old = os.environ.get("IHT_DOWNLOAD_JOBS")
        os.environ["IHT_DOWNLOAD_JOBS"] = "3"
        try:
            self.assertEqual(resolve_jobs(1), 1)
            self.assertEqual(resolve_jobs(None), 3)
        finally:
            if old is None:
                os.environ.pop("IHT_DOWNLOAD_JOBS", None)
            else:
                os.environ["IHT_DOWNLOAD_JOBS"] = old

    def test_jobs_must_be_positive(self) -> None:
        from download_jobs import resolve_jobs

        with self.assertRaises(ValueError):
            resolve_jobs(0)


class MapDaysTests(unittest.TestCase):
    def test_jobs_one_runs_serially(self) -> None:
        from download_jobs import map_days

        active = 0
        max_active = 0
        lock = threading.Lock()

        def worker(day: str) -> str:
            nonlocal active, max_active
            with lock:
                active += 1
                max_active = max(max_active, active)
            time.sleep(0.05)
            with lock:
                active -= 1
            return day

        result = map_days(["a", "b", "c"], worker, jobs=1)
        self.assertEqual(result, ["a", "b", "c"])
        self.assertEqual(max_active, 1)

    def test_jobs_many_run_concurrently(self) -> None:
        from download_jobs import map_days

        active = 0
        max_active = 0
        lock = threading.Lock()
        started = threading.Barrier(3, timeout=2)

        def worker(day: str) -> str:
            nonlocal active, max_active
            with lock:
                active += 1
                max_active = max(max_active, active)
            started.wait()
            time.sleep(0.02)
            with lock:
                active -= 1
            return day

        result = map_days(["a", "b", "c"], worker, jobs=3)
        self.assertEqual(sorted(result), ["a", "b", "c"])
        self.assertGreaterEqual(max_active, 2)

    def test_worker_failure_fails_the_batch(self) -> None:
        from download_jobs import map_days

        def worker(day: str) -> str:
            if day == "b":
                raise RuntimeError("download failed")
            return day

        with self.assertRaises(RuntimeError):
            map_days(["a", "b", "c"], worker, jobs=2)


class Era5SkipOverwriteTests(unittest.TestCase):
    def _write_grib(self, path: Path) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"GRIB" + b"\0" * 1200)

    def setUp(self) -> None:
        import tempfile

        self._tmp = tempfile.TemporaryDirectory()
        self.folder = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_skip_when_both_parts_valid(self) -> None:
        from download_jobs import era5_parts_to_fetch

        part1 = self.folder / "part1.grib"
        part2 = self.folder / "part2.grib"
        self._write_grib(part1)
        self._write_grib(part2)
        self.assertEqual(era5_parts_to_fetch(part1, part2, overwrite=False), [])

    def test_fetch_only_missing_or_invalid_part(self) -> None:
        from download_jobs import era5_parts_to_fetch

        part1 = self.folder / "part1.grib"
        part2 = self.folder / "part2.grib"
        self._write_grib(part1)
        part2.write_bytes(b"bad")
        self.assertEqual(
            era5_parts_to_fetch(part1, part2, overwrite=False),
            [part2],
        )

    def test_overwrite_fetches_valid_existing_parts(self) -> None:
        from download_jobs import era5_parts_to_fetch

        part1 = self.folder / "part1.grib"
        part2 = self.folder / "part2.grib"
        self._write_grib(part1)
        self._write_grib(part2)
        self.assertEqual(
            era5_parts_to_fetch(part1, part2, overwrite=True),
            [part1, part2],
        )


class GlorysSkipOverwriteTests(unittest.TestCase):
    def setUp(self) -> None:
        import tempfile

        self._tmp = tempfile.TemporaryDirectory()
        self.folder = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_default_skips_when_validator_accepts_file(self) -> None:
        from download_jobs import glorys_should_fetch

        path = self.folder / "day.nc"
        path.write_bytes(b"nc")
        self.assertFalse(glorys_should_fetch(path, overwrite=False, valid=True))

    def test_fetches_missing_or_invalid_file(self) -> None:
        from download_jobs import glorys_should_fetch

        missing = self.folder / "missing.nc"
        self.assertTrue(glorys_should_fetch(missing, overwrite=False, valid=False))
        present = self.folder / "bad.nc"
        present.write_bytes(b"bad")
        self.assertTrue(glorys_should_fetch(present, overwrite=False, valid=False))

    def test_overwrite_fetches_even_if_valid(self) -> None:
        from download_jobs import glorys_should_fetch

        path = self.folder / "day.nc"
        path.write_bytes(b"nc")
        self.assertTrue(glorys_should_fetch(path, overwrite=True, valid=True))


if __name__ == "__main__":
    unittest.main()
