#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Download GLORYS reanalysis-interim (daily) via Copernicus Marine."""
import argparse
import os
import subprocess
import sys
import threading
from datetime import datetime
from pathlib import Path

import copernicusmarine

_PRE_ROOT = Path(__file__).resolve().parents[1]
if str(_PRE_ROOT) not in sys.path:
    sys.path.insert(0, str(_PRE_ROOT))

from download_jobs import (  # noqa: E402
    date_range_yyyymmdd,
    glorys_should_fetch,
    map_days,
    resolve_jobs,
)

_PRINT_LOCK = threading.Lock()


def _log(message: str) -> None:
    with _PRINT_LOCK:
        print(message, flush=True)


def _nc_valid(path: str) -> bool:
    if not (os.path.isfile(path) and os.path.getsize(path) > 0):
        return False
    try:
        result = subprocess.run(
            ["ncdump", "-h", path],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        return result.returncode == 0
    except FileNotFoundError:
        return False


def download_day(current_date: datetime, overwrite: bool, out_dir: str, username, password) -> None:
    current_date_str = current_date.strftime("%Y-%m-%dT%H:%M:%S")
    out_name = f"GLORYS_Reanalysis_LO_{current_date_str}.nc"
    out_path = os.path.join(out_dir, out_name)
    valid = _nc_valid(out_path)
    if not glorys_should_fetch(out_path, overwrite=overwrite, valid=valid):
        _log(f"[skip] {out_path} (valid NetCDF; pass --overwrite to re-download)")
        return

    kwargs = dict(
        dataset_id="cmems_mod_glo_phy_myint_0.083deg_P1D-m",
        variables=["so", "thetao", "uo", "vo", "zos"],
        minimum_longitude=89.5,
        maximum_longitude=145.5,
        minimum_latitude=-15.5,
        maximum_latitude=15.5,
        start_datetime=current_date_str,
        end_datetime=current_date_str,
        minimum_depth=0.494,
        maximum_depth=5727.9169921875,
        output_filename=out_name,
        output_directory=out_dir,
        force_download=True if overwrite else False,
    )
    if username and password:
        kwargs["username"] = username
        kwargs["password"] = password
    copernicusmarine.subset(**kwargs)


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Download GLORYS reanalysis-interim for a date range"
    )
    parser.add_argument("start_date", help="Start date in YYYYMMDD format")
    parser.add_argument("end_date", help="End date in YYYYMMDD format")
    parser.add_argument("--overwrite", action="store_true", help="Force re-download even if valid NetCDF already exists")
    parser.add_argument("--jobs", type=int, default=None, help="Concurrent day downloads (default: IHT_DOWNLOAD_JOBS or 4)")
    args = parser.parse_args()

    start_date = datetime.strptime(args.start_date, "%Y%m%d")
    end_date = datetime.strptime(args.end_date, "%Y%m%d")
    overwrite = args.overwrite or os.environ.get("IHT_OVERWRITE", "0") in (
        "1",
        "true",
        "TRUE",
        "yes",
        "YES",
    )
    jobs = resolve_jobs(args.jobs)

    cawo = os.environ.get("CAWO_INPUT")
    if not cawo:
        print("ERROR: CAWO_INPUT is not set", file=sys.stderr)
        sys.exit(1)
    out_dir = os.path.join(cawo, "mercator")
    os.makedirs(out_dir, exist_ok=True)

    username = (
        os.environ.get("COPERNICUSMARINE_SERVICE_USERNAME")
        or os.environ.get("CMEMS_USERNAME")
        or None
    )
    password = (
        os.environ.get("COPERNICUSMARINE_SERVICE_PASSWORD")
        or os.environ.get("CMEMS_PASSWORD")
        or None
    )

    print("Start:", start_date)
    print("End:", end_date)
    print(f"overwrite={overwrite} jobs={jobs}  out_dir={out_dir}")

    days = list(date_range_yyyymmdd(start_date, end_date))
    map_days(
        days,
        lambda day: download_day(day, overwrite, out_dir, username, password),
        jobs,
    )


if __name__ == "__main__":
    main()
