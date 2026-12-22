# 2016 forcing checklist (reported inventory)

**Scan:** 2026-12-22T06:40:56Z
**Range:** 20160101 through padding 20170101 (367 days). Leap year 2016 has 366 hindcast days.
**Claim level:** reported directory/file counts. Not VERIFIED, not ACCEPTED.

## Warm-start triad f20151231

Status: OK (unchanged). WRF rst 5952, SWAN rst 672, ROMS rst >= 10 GB.

## Forcing completeness

| Product | Complete | Missing | Notes |
|---------|---------:|--------:|-------|
| ERA5 surface | 367 | 0 | skip download |
| ERA5 pressure-level | 30 | 337 | complete through 20160130 |
| ERA5 waves | 87 | 280 | complete through 20160327 |
| GLORYS | 334 | 33 | most of 2016; some late-year days still missing |
| WPS real | 1 | 366 | waits for ERA5 |
| SWAN bcs 340 | 1 | 366 | waits for waves |
| ROMS ocnG | 1 | 366 | waits for GLORYS |

Pipeline still in tmux `hindcast`. No `2016_FORCING_OK`. No production jobs.
