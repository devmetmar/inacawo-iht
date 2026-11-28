#!/bin/bash
# February 2015 CLS warm-start orchestrator (all stages → one log).
# Invoked by run_feb2015_cls_chain.sbatch; do not run on the login node.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_FEB2015_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_FEB2015_LOG:-${LOG_DIR}/feb2015_cls_chain_${STAMP}.log}"
mkdir -p "${LOG_DIR}"

# Slurm --output already points at LOG. Keep line buffering for live tail -f.
if [[ -n "${SLURM_JOB_ID:-}" ]]; then
  stdbuf -oL -eL true >/dev/null 2>&1 || true
fi

banner() {
  echo
  echo "================================================================"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"
  echo "================================================================"
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

banner "February 2015 CLS warm-start driver start"
echo "log=${LOG}"
echo "host=$(hostname) job=${SLURM_JOB_ID:-none} partition=${SLURM_JOB_PARTITION:-none}"

cd "${WORK_BASE}"
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

CLS=/scratch/cawohdcst/data
FT2_IN="${CAWO_INPUT}"
FT2_RUN="${CAWO_HINDCAST_RUN}"
FT2_OUT="${CAWO_OUTPUT}"
PRIOR=20150131
WRF_TAG="wrfrst_d01_2015-02-01_12:00:00"

# ---------------------------------------------------------------------------
# Stage 1: finish CLS triad (wrfrst shards)
# ---------------------------------------------------------------------------
banner "STAGE triad: finish CLS wrfrst into ft2 f${PRIOR}"
CLS_RUN="${CLS}/cawo_hindcast_run/f${PRIOR}"
FT2_PRIOR="${FT2_RUN}/f${PRIOR}"
mkdir -p "${FT2_PRIOR}"

copied=0
for ((i = 0; i <= 5951; i++)); do
  name=$(printf '%s_%04d' "${WRF_TAG}" "${i}")
  src="${CLS_RUN}/${name}"
  dst="${FT2_PRIOR}/${name}"
  [[ -f "${src}" ]] || die "CLS missing ${src}"
  if [[ -L "${src}" ]]; then
    die "CLS ${src} is a symlink"
  fi
  if [[ -f "${dst}" ]] && [[ "$(stat -c%s "${dst}")" -eq "$(stat -c%s "${src}")" ]]; then
    continue
  fi
  cp -aL "${src}" "${dst}"
  copied=$((copied + 1))
  if (( copied % 200 == 0 )); then
    echo "wrfrst copied=${copied} last=${name}"
  fi
done

wrf_n=$(ls "${FT2_PRIOR}/${WRF_TAG}_"* 2>/dev/null | wc -l)
swan_n=$(ls "${FT2_PRIOR}/swan_rst.20150201.120000.dat"* 2>/dev/null | wc -l)
roms_rst="${FT2_OUT}/f${PRIOR}/cawo_g2.8.0_rst_${PRIOR}_12.nc"
[[ "${wrf_n}" -eq 5952 ]] || die "wrfrst count ${wrf_n} != 5952"
[[ "${swan_n}" -eq 672 ]] || die "swan_rst count ${swan_n} != 672"
[[ -f "${roms_rst}" ]] || die "missing ROMS rst ${roms_rst}"
if find "${FT2_PRIOR}" -maxdepth 1 -type l -name "${WRF_TAG}_*" | grep -q .; then
  die "symlink wrfrst under ${FT2_PRIOR}"
fi
echo "triad wrfrst=${wrf_n} swan=${swan_n} roms=${roms_rst} newly_copied=${copied}"
echo "STAGE_TRIAD_OK"

# ---------------------------------------------------------------------------
# Stage 2: copy Feb 3 .. Mar 1 forcing from CLS
# ---------------------------------------------------------------------------
banner "STAGE forcing: CLS → ft2 for 20150203..20150301"
copy_tree() {
  local src="$1" dest="$2"
  mkdir -p "${dest}"
  cp -aL "${src}/." "${dest}/"
}

day=20150203
while [[ "${day}" -le 20150301 ]]; do
  echo "forcing ${day}"
  [[ -d "${CLS}/era5/era5_${day}" ]] || die "CLS era5 missing ${day}"
  [[ -d "${CLS}/swan_bcs/era5_${day}" ]] || die "CLS swan_bcs missing ${day}"
  [[ -f "${CLS}/roms_forcing/f${day}/ocnG/ocean_clm.nc" ]] || die "CLS ocean_clm missing ${day}"
  [[ -f "${CLS}/roms_forcing/f${day}/ocnG/ocean_bry.nc" ]] || die "CLS ocean_bry missing ${day}"
  copy_tree "${CLS}/era5/era5_${day}" "${FT2_IN}/era5/era5_${day}"
  copy_tree "${CLS}/swan_bcs/era5_${day}" "${FT2_IN}/swan_bcs/era5_${day}"
  mkdir -p "${FT2_IN}/roms_forcing/f${day}/ocnG"
  cp -aL \
    "${CLS}/roms_forcing/f${day}/ocnG/ocean_clm.nc" \
    "${CLS}/roms_forcing/f${day}/ocnG/ocean_bry.nc" \
    "${FT2_IN}/roms_forcing/f${day}/ocnG/"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done

# sanity: no symlinks in a sample day
if find "${FT2_IN}/era5/era5_20150215" "${FT2_IN}/swan_bcs/era5_20150215" \
  "${FT2_IN}/roms_forcing/f20150215" -type l 2>/dev/null | grep -q .; then
  die "symlink found in staged forcing"
fi
echo "STAGE_FORCING_OK"

# ---------------------------------------------------------------------------
# Stage 3: WPS ungrib → metgrid → real on DEV1
# ---------------------------------------------------------------------------
banner "STAGE wps: ungrib,metgrid,real 20150201..20150228 on DEV1"
stdbuf -oL -eL bash "${WORK_BASE}/preprocess/run_preprocess.bash" \
  --start 20150201 --end 20150228 \
  --stage wps \
  --partition DEV1 \
  --wait \
  -v

day=20150201
while [[ "${day}" -le 20150228 ]]; do
  real_dir="${WPS_RUN_DIR}/era5_${day}/real"
  for name in wrfinput_d01 wrfbdy_d01 wrflowinp_d01; do
    [[ -f "${real_dir}/${name}" ]] || die "missing ${real_dir}/${name}"
    [[ ! -L "${real_dir}/${name}" ]] || die "symlink ${real_dir}/${name}"
  done
  echo "wps real OK ${day}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_WPS_OK"

# ---------------------------------------------------------------------------
# Stage 4: hindcast setup + namelist check
# ---------------------------------------------------------------------------
banner "STAGE setup: run_hindcast 20150201..20150228 --stage setup"
stdbuf -oL -eL bash "${WORK_BASE}/hindcast_run/run_hindcast.bash" \
  --start 20150201 --end 20150228 \
  --stage setup \
  -v

python3 - <<'PY'
from datetime import datetime, timedelta
from pathlib import Path
import os

root = Path(os.environ["CAWO_HINDCAST_RUN"])
out = Path(os.environ["CAWO_OUTPUT"])
day = datetime(2015, 2, 1)
end = datetime(2015, 2, 28)
while day <= end:
    tag = day.strftime("%Y%m%d")
    yest = (day - timedelta(days=1)).strftime("%Y%m%d")
    roms = (root / f"f{tag}" / "roms.in").read_text()
    wrf = (root / f"f{tag}" / "namelist.input").read_text()
    swan = (root / f"f{tag}" / "swan.in").read_text()
    ini = f"ININAME == {out}/f{yest}/cawo_g2.8.0_rst_{yest}_12.nc"
    hot = f"INITIAL HOTSTART MULTIPLE '../f{yest}/swan_rst.{tag}.120000.dat'"
    rst = "RST_INNAME                          = '../f{yest}/wrfrst_d<domain>_<date>',".format(yest=yest)
    checks = {
        "NRREC==-1": "NRREC == -1" in roms,
        "no cold ININAME": "ocean_ini.nc" not in roms.split("ININAME ==")[1].splitlines()[0],
        "ININAME": ini in roms,
        "restart": "restart                             = .true.," in wrf,
        "RST_INNAME": rst in wrf,
        "HOTSTART": hot in swan,
    }
    bad = [name for name, ok in checks.items() if not ok]
    print(tag, "OK" if not bad else "FAIL " + ",".join(bad))
    if bad:
        raise SystemExit(1)
    day += timedelta(days=1)
print("NAMELIST_OK")
PY
echo "STAGE_SETUP_OK"

# ---------------------------------------------------------------------------
# Stage 5: submit HDCAST chain with --wait
# ---------------------------------------------------------------------------
banner "STAGE submit: run_hindcast 20150201..20150228 --stage submit"
stdbuf -oL -eL bash "${WORK_BASE}/hindcast_run/run_hindcast.bash" \
  --start 20150201 --end 20150228 \
  --stage submit \
  -v
echo "STAGE_SUBMIT_OK"

# ---------------------------------------------------------------------------
# Stage 6: update findings report (reported only)
# ---------------------------------------------------------------------------
banner "STAGE findings: update warm-start report"
REPORT="${HOME}/inacawo-hindcast-progress/docs/reports/cls_baseline_warm_start_findings.md"
python3 - <<'PY'
from pathlib import Path

path = Path.home() / "inacawo-hindcast-progress/docs/reports/cls_baseline_warm_start_findings.md"
text = path.read_text()
needle = "A `20150201` continuation has not been submitted."
replacement = (
    "On 2026-11-26 ft2 submitted a warm-start chain **20150201–20150228** from the CLS "
    "`20150131` triad (not from the diverged January ft2 restarts). Unified log: "
    "`$WORK_BASE/logs/hindcast/feb2015_cls_chain_*.log`. Claim level reported only. "
    "No CLS February history exists for identity comparison."
)
if needle not in text:
    raise SystemExit("status needle missing in findings report")
text2 = text.replace(needle, replacement, 1)
text2 = text2.replace(
    "| Deferred | `20150201` continuation is not submitted |",
    "| Done (reported) | ft2 warm start `20150201`–`20150228` from CLS `20150131`; see unified hindcast log |",
)
text2 = text2.replace(
    "| Next | Operator decision to stage triad into ft2 and submit warm-start `20150201` |",
    "| Next | Operator decision on postprocess / inventory for February 2015 outputs |",
)
added = replacement
for token in ("/home/", "/scratch/", "period_2015"):
    if token in added:
        raise SystemExit(f"introduced forbidden token {token}")
path.write_text(text2)
print("updated", path)
PY

echo "FEB2015_CHAIN_OK"
banner "February 2015 CLS warm-start driver finished"
