# Plan: Continue ft2 hindcast 20150301–20151231 (storage-aware)

## Goal
Warm-start from ft2 `f20150228` triad through **20151231**. Single DEV1 driver + one log. HDCAST on racks 5–6 (`mdc[372-557]`). Copy not symlink.

## Workspace boundary (hard)
- **Writable:** only `cawohdcst_ft2` (`/home/cawohdcst_ft2`, `/scratch/cawohdcst_ft2`, and ft2 logs under `inacawo-iht/logs`).
- **Read-only:** all of `cawohdcst` (`/home/cawohdcst`, `/scratch/cawohdcst`, including `mercator`, `data`, CLS run/output). **Never create, edit, delete, prune, sbatch, or chmod** there — copy *from* CLS into ft2 only.

## Scratch availability (2026-11-27)
| Filesystem | Size | Used | Avail | Use% |
|---|---:|---:|---:|---:|
| `/scratch` | 2.1P | 1.7P | **266T** | 87% |

Shared Lustre — free space can shrink from other users. Treat 266T as a soft ceiling, not a private quota.

## Current ft2 footprint
| Path | Size | Notes |
|---|---:|---|
| `cawo_output` | 9.7T | ~**282 GiB/day** (wrfplev ~152G + roms his/rst ~93G) |
| `cawo_input` | 1.7T | WPS `era5_*` dominates (~50 GiB/day) |
| `cawo_hindcast_run` | 3.8T | ~**105 GiB/day** (wrfrst ~43G + wrfout ~31G + inputs) |
| Mercator archive (CLS) | 974G | `/scratch/cawohdcst/mercator` — **do not full-copy** |
| Mercator gap 2015-09-29→2016-01-02 | **~9 GiB** | 95 × ~97 MiB files — stage only this |

## Growth estimate Mar–Dec (306 days)
| Policy | Added | Fits in 266T? |
|---|---:|---|
| **NAIVE** (keep all run + full WPS + full Mercator) | ~**132 TiB** (+974G Mercator) | Yes, but thin shared headroom |
| **SMART** (below) | ~**90 TiB** | Yes; ~66% of current free |

Dominant term is always `cawo_output` (~84 TiB). Cannot avoid if full history is retained.

## Storage policy (mandatory)
1. **Mercator:** copy only `GLORYS_Reanalysis_LO_2015-09-29` … `2016-01-02` into `$CAWO_INPUT/mercator` (~9 GiB). Never copy the full 974G tree.
2. **WPS prune:** after `real` OK for day D, delete `$WPS_RUN_DIR/era5_D/{metgrid,ungrib}` (~37 GiB/day). Keep `real/` only (~13 GiB).
3. **Run-dir prune:** after day D succeeds and D+1 has started (or D restart triad verified), delete `$CAWO_HINDCAST_RUN/f{D-2}` except keep last **2** days for restart. Saves ~31 TiB vs keep-all.
4. **Forcing copy:** CLS `era5`/`swan_bcs`/`roms_forcing` only for needed days (era5+swan ~185 MiB/day; roms clm+bry ~3.3 GiB/day). ROMS CLS ends **20150928**; generate 20150929–20160101 via Mercator+roms-gcawo. SWAN generate **20151231** and **20160101**.
5. **df gate:** before each monthly batch and before HDCAST submit, require `/scratch` Avail ≥ **40T**. Abort batch with clear log line if not.
6. **CLS/cawohdcst is read-only.** Stage into ft2 paths only. Prune WPS/run only under `/scratch/cawohdcst_ft2/...`.

## Restart
- Prior day: ft2 `f20150228` (ROMS rst in `cawo_output`, WRF/SWAN rst in `cawo_hindcast_run`).
- NRREC=-1, ININAME prior rst, WRF restart, SWAN HOTSTART. No `--day1`.

## Stages
1. **Stage Mercator gap** → `$CAWO_INPUT/mercator` (copy, verify count=95, no symlinks).
2. **Stage CLS forcing** `20150302`–`20150928` (era5 + swan_bcs + roms clm/bry); `20150929`–`20160101` era5+swan from CLS where present; generate missing ROMS/SWAN.
3. **WPS** `20150301`–`20151231` on DEV1 (TCP); prune metgrid/ungrib after real OK; validate wrfinput/wrfbdy/wrflowinp.
4. **Setup** namelists for full range; spot-check NRREC/ININAME/HOTSTART on month starts.
5. **Submit** HDCAST `--wait` `20150301`–`20151231`, `#SBATCH --nodelist=mdc[372-557]`, prune run dirs older than 2 days after each success.
6. **Findings:** reported-only note in warm-start report.

## Driver
- Mirror Feb pattern: `logs/hindcast/run_mar_dec2015_chain.{sh,sbatch}` + `*_latest.log` symlink.
- Monthly sub-batches OK internally for WPS/forcing, but one orchestrator / one user-facing log.
- Resume-safe: skip days with complete output triad.

## Out of scope
- Edits under `inacawo-src` / IHT product source (ops scripts under `logs/` OK).
- Symlinks for data products.
- Any mutation under `/home/cawohdcst` or `/scratch/cawohdcst` (read-only).
