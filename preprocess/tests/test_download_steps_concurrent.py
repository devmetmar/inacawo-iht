#!/usr/bin/env python3
"""Download data-type steps must run concurrently by default."""
from __future__ import annotations

import os
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PREPROCESS = ROOT / "preprocess" / "run_preprocess.bash"


class DownloadStepsConcurrentTests(unittest.TestCase):
    def _dry_run(self, *extra: str) -> str:
        env = os.environ.copy()
        proc = subprocess.run(
            [
                "bash",
                str(PREPROCESS),
                "--start",
                "20190508",
                "--end",
                "20190508",
                "--stage",
                "download",
                "--dry-run",
                "--exact-dates",
                *extra,
            ],
            cwd=str(ROOT),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout)
        log_line = proc.stdout.strip().splitlines()[-1]
        log_path = Path(log_line)
        self.assertTrue(log_path.is_file(), proc.stdout)
        return log_path.read_text(encoding="utf-8", errors="replace")

    def test_download_steps_default_to_concurrent(self) -> None:
        log = self._dry_run()
        self.assertIn("[preprocess] download_steps=concurrent", log)
        for needle in (
            "get_era5_surface_automate.py",
            "get_era5_pl_automate.py",
            "get_era5_waves.py",
            "get_glorys_reanalysis.py",
        ):
            self.assertIn(needle, log)

    def test_wps_steps_stay_serial_after_download(self) -> None:
        env = os.environ.copy()
        proc = subprocess.run(
            [
                "bash",
                str(PREPROCESS),
                "--start",
                "20190508",
                "--end",
                "20190508",
                "--stage",
                "wps",
                "--dry-run",
                "--exact-dates",
            ],
            cwd=str(ROOT),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout)
        log = Path(proc.stdout.strip().splitlines()[-1]).read_text(
            encoding="utf-8", errors="replace"
        )
        self.assertNotIn("download_steps=concurrent", log)
        ungrib = log.find("slurm_run_ungrib.bash")
        metgrid = log.find("slurm_run_metgrid.bash")
        real = log.find("slurm_run_real.bash")
        self.assertGreater(ungrib, -1)
        self.assertGreater(metgrid, ungrib)
        self.assertGreater(real, metgrid)


if __name__ == "__main__":
    unittest.main()
