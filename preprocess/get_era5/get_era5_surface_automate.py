#!/usr/bin/env python3
import argparse
import os
import sys
import threading
from datetime import datetime, timedelta
from pathlib import Path

import cdsapi

_PRE_ROOT = Path(__file__).resolve().parents[1]
if str(_PRE_ROOT) not in sys.path:
    sys.path.insert(0, str(_PRE_ROOT))

from download_jobs import (  # noqa: E402
    date_range_yyyymmdd,
    era5_parts_to_fetch,
    grib_valid,
    map_days,
    resolve_jobs,
)

_PRINT_LOCK = threading.Lock()
_THREAD_STATE = threading.local()

DATASET = "reanalysis-era5-single-levels"
VARIABLES = [
    "10m_u_component_of_wind",
    "10m_v_component_of_wind",
    "2m_dewpoint_temperature",
    "2m_temperature",
    "mean_sea_level_pressure",
    "sea_surface_temperature",
    "surface_pressure",
    "skin_temperature",
    "snow_density",
    "snow_depth",
    "soil_temperature_level_1",
    "soil_temperature_level_2",
    "soil_temperature_level_3",
    "soil_temperature_level_4",
    "volumetric_soil_water_layer_1",
    "volumetric_soil_water_layer_2",
    "volumetric_soil_water_layer_3",
    "volumetric_soil_water_layer_4",
    "land_sea_mask",
    "sea_ice_cover",
]
AREA = [15.5, 89.5, -15.5, 145.5]


def _env_overwrite() -> bool:
    return os.environ.get("IHT_OVERWRITE", "0") in ("1", "true", "TRUE", "yes", "YES")


def _log(message: str) -> None:
    with _PRINT_LOCK:
        print(message, flush=True)


def _client() -> cdsapi.Client:
    client = getattr(_THREAD_STATE, "client", None)
    if client is None:
        client = cdsapi.Client()
        _THREAD_STATE.client = client
    return client


def download_day(current_date: datetime, overwrite: bool) -> None:
    next_day = current_date + timedelta(days=1)
    day1_times = [f"{hour:02d}:00" for hour in range(12, 24)]
    day2_times = [f"{hour:02d}:00" for hour in range(0, 14)]
    folder_name = Path(os.environ["CAWO_INPUT"]) / "era5" / f"era5_{current_date.strftime('%Y%m%d')}"
    folder_name.mkdir(parents=True, exist_ok=True)
    part1 = folder_name / "era5_surface_part1.grib"
    part2 = folder_name / "era5_surface_part2.grib"
    needed = era5_parts_to_fetch(part1, part2, overwrite=overwrite)
    if not needed:
        _log(f"[skip] {folder_name} (valid GRIB; pass --overwrite to re-download)")
        return

    requests = {
        part1: {
            "product_type": "reanalysis",
            "variable": VARIABLES,
            "year": str(current_date.year),
            "month": f"{current_date.month:02d}",
            "day": f"{current_date.day:02d}",
            "time": day1_times,
            "data_format": "grib",
            "area": AREA,
        },
        part2: {
            "product_type": "reanalysis",
            "variable": VARIABLES,
            "year": str(next_day.year),
            "month": f"{next_day.month:02d}",
            "day": f"{next_day.day:02d}",
            "time": day2_times,
            "data_format": "grib",
            "area": AREA,
        },
    }
    for part in (part1, part2):
        if part not in needed and grib_valid(part):
            _log(f"[skip] {part}")
            continue
        _log(f"Downloading {part}")
        _client().retrieve(DATASET, requests[part]).download(str(part))


def main() -> None:
    parser = argparse.ArgumentParser(description="Download ERA5 surface for a date range")
    parser.add_argument("start_date", help="Start date in YYYYMMDD format")
    parser.add_argument("end_date", help="End date in YYYYMMDD format")
    parser.add_argument("--overwrite", action="store_true", help="Force re-download even if valid GRIB already exists")
    parser.add_argument("--jobs", type=int, default=None, help="Concurrent day downloads (default: IHT_DOWNLOAD_JOBS or 4)")
    args = parser.parse_args()

    start_date = datetime.strptime(args.start_date, "%Y%m%d")
    end_date = datetime.strptime(args.end_date, "%Y%m%d")
    overwrite = args.overwrite or _env_overwrite()
    jobs = resolve_jobs(args.jobs)

    print("Start:", start_date)
    print("End:", end_date)
    print(f"overwrite={overwrite} jobs={jobs}")

    days = list(date_range_yyyymmdd(start_date, end_date))
    map_days(days, lambda day: download_day(day, overwrite), jobs)


if __name__ == "__main__":
    main()
