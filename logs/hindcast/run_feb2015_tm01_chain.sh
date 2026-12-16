#!/bin/bash
# February 2015 TM01 rerun orchestrator (patched COAWST binary).
# Reruns 20150201-20150228 warm-start from the CLS 20150131 triad (same
# start as the original Nov 2026 chain) so history gains Pwave_bot
# (SWAN TM01 via TMBOT, manual rev01 section 2.2), then postprocesses
# roms2d -> ocean2d with sea_surface_wave_mean_period.
# Invoked by run_feb2015_tm01_chain.sbatch; do not run on the login node.
# Writable: ft2 only. CLS /scratch/cawohdcst is read-only (never written).
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_FEB2015_TM01_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_FEB2015_TM01_LOG:-${LOG_DIR}/feb2015_tm01_chain_${STAMP}.log}"
mkdir -p "${LOG_DIR}"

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

df_gate() {
  local avail_t min_t
  min_t="${MIN_SCRATCH_TIB:-40}"
  avail_t=$(df -B1 /scratch | awk 'NR==2 {printf "%d", $4/1024/1024/1024/1024}')
  echo "[df_gate] /scratch avail_TiB=${avail_t} min=${min_t}"
  [[ "${avail_t}" -ge "${min_t}" ]] || die "/scratch avail ${avail_t} TiB < ${min_t} TiB"
}

day_complete() {
  local day="$1"
  local rst="${FT2_OUT}/f${day}/cawo_g2.8.0_rst_${day}_12.nc"
  [[ -f "${rst}" ]] || return 1
  local sz
  sz=$(stat -c%s "${rst}")
  [[ "${sz}" -ge 10000000000 ]]
}

banner "February 2015 TM01 rerun driver start"
echo "log=${LOG}"
echo "host=$(hostname) job=${SLURM_JOB_ID:-none} partition=${SLURM_JOB_PARTITION:-none}"

cd "${WORK_BASE}"
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

FT2_RUN="${CAWO_HINDCAST_RUN}"
FT2_OUT="${CAWO_OUTPUT}"
FT2_POST="${CAWO_POST}"
PRIOR=20150131
START=20150201
END=20150228
NEW_MD5="e9a23c3f6b13aaf26c5fdec8e8ade2b1"
df_gate

# ---------------------------------------------------------------------------
# Stage 0: verify CLS 20150131 triad staged in ft2 (read-only check)
# ---------------------------------------------------------------------------
banner "STAGE triad: verify ft2 f${PRIOR}"
FT2_PRIOR="${FT2_RUN}/f${PRIOR}"
WRF_TAG="wrfrst_d01_2015-02-01_12:00:00"
wrf_n=$(ls "${FT2_PRIOR}/${WRF_TAG}_"* 2>/dev/null | wc -l)
swan_n=$(ls "${FT2_PRIOR}/swan_rst.20150201.120000.dat"* 2>/dev/null | wc -l)
roms_rst="${FT2_OUT}/f${PRIOR}/cawo_g2.8.0_rst_${PRIOR}_12.nc"
[[ "${wrf_n}" -eq 5952 ]] || die "wrfrst count ${wrf_n} != 5952 under ${FT2_PRIOR}"
[[ "${swan_n}" -eq 672 ]] || die "swan_rst count ${swan_n} != 672 under ${FT2_PRIOR}"
[[ -f "${roms_rst}" ]] || die "missing ROMS rst ${roms_rst}"
echo "triad OK wrfrst=${wrf_n} swan=${swan_n} roms=${roms_rst}"
echo "STAGE_TRIAD_OK"

# ---------------------------------------------------------------------------
# Stage 1: setup (idempotent re-stage with patched binary + templates)
# ---------------------------------------------------------------------------
banner "STAGE setup: run_hindcast ${START}..${END} --stage setup"
stdbuf -oL -eL bash "${WORK_BASE}/hindcast_run/run_hindcast.bash" \
  --start "${START}" --end "${END}" \
  --stage setup \
  -v

banner "STAGE nodelist: inject mdc[372-557] into staged day slurm scripts"
python3 - <<'PY'
from datetime import datetime, timedelta
from pathlib import Path
import os

root = Path(os.environ["CAWO_HINDCAST_RUN"])
line = "#SBATCH --nodelist=mdc[372-557]  # HPC racks 5-6 (iswr4+iswr5)\n"
day = datetime(2015, 2, 1)
end = datetime(2015, 2, 28)
while day <= end:
    tag = day.strftime("%Y%m%d")
    script = root / f"f{tag}" / "slurm_run_cawo_3way_hdcst.bash"
    if not script.is_file():
        raise SystemExit(f"missing {script}")
    text = script.read_text()
    if "nodelist=mdc[372-557]" in text:
        print("nodelist ok", tag)
    else:
        needle = "#SBATCH --partition=HDCAST\n"
        if needle not in text:
            raise SystemExit(f"partition line missing in {script}")
        script.write_text(text.replace(needle, needle + line, 1))
        print("nodelist injected", tag)
    day += timedelta(days=1)
print("NODELIST_OK")
PY

python3 - <<'PY'
from datetime import datetime, timedelta
from pathlib import Path
import hashlib
import os

root = Path(os.environ["CAWO_HINDCAST_RUN"])
out = Path(os.environ["CAWO_OUTPUT"])
new_md5 = "e9a23c3f6b13aaf26c5fdec8e8ade2b1"
day = datetime(2015, 2, 1)
end = datetime(2015, 2, 28)
while day <= end:
    tag = day.strftime("%Y%m%d")
    yest = (day - timedelta(days=1)).strftime("%Y%m%d")
    run = root / f"f{tag}"
    roms = (run / "roms.in").read_text()
    wrf = (run / "namelist.input").read_text()
    swan = (run / "swan.in").read_text()
    md5 = hashlib.md5((run / "coawstM").read_bytes()).hexdigest()
    ini = f"ININAME == {out}/f{yest}/cawo_g2.8.0_rst_{yest}_12.nc"
    hot = f"INITIAL HOTSTART MULTIPLE '../f{yest}/swan_rst.{tag}.120000.dat'"
    rst = "RST_INNAME                          = '../f{yest}/wrfrst_d<domain>_<date>',".format(yest=yest)
    checks = {
        "binary_md5": md5 == new_md5,
        "Hout(idWpbt)==T": "Hout(idWpbt) == T" in roms,
        "reset_simulation_start": "reset_simulation_start" in wrf,
        "NRREC==-1": "NRREC == -1" in roms,
        "ININAME": ini in roms,
        "RST_INNAME": rst in wrf,
        "HOTSTART": hot in swan,
        "nodelist": "nodelist=mdc[372-557]" in (run / "slurm_run_cawo_3way_hdcst.bash").read_text(),
    }
    bad = [name for name, ok in checks.items() if not ok]
    print(tag, "OK" if not bad else "FAIL " + ",".join(bad))
    if bad:
        raise SystemExit(1)
    day += timedelta(days=1)
print("STAGED_OK")
PY
echo "STAGE_SETUP_OK"
df_gate

# ---------------------------------------------------------------------------
# Stage 2: submit HDCAST chain sequentially (driver waits per day)
# ---------------------------------------------------------------------------
banner "STAGE submit: run_hindcast ${START}..${END} --stage submit"
stdbuf -oL -eL bash "${WORK_BASE}/hindcast_run/run_hindcast.bash" \
  --start "${START}" --end "${END}" \
  --stage submit \
  -v

day="${START}"
while [[ "${day}" -le "${END}" ]]; do
  day_complete "${day}" || die "day ${day} incomplete after submit (no full ROMS rst)"
  echo "complete ${day}"
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_SUBMIT_OK"
df_gate

# ---------------------------------------------------------------------------
# Stage 3: postprocess roms2d -> ocean2d (with sea_surface_wave_mean_period)
# ---------------------------------------------------------------------------
banner "STAGE postprocess: run_postprocess ${START}..${END} --stage roms2d"
stdbuf -oL -eL bash "${WORK_BASE}/postprocess/run_postprocess.bash" \
  --start "${START}" --end "${END}" \
  --stage roms2d \
  -v
echo "STAGE_POSTPROCESS_OK"

# ---------------------------------------------------------------------------
# Stage 4: verification summary (reported claim level)
# ---------------------------------------------------------------------------
banner "STAGE verify: Pwave_bot in history, mean period in ocean2d"
python3 - <<'PY'
from datetime import datetime, timedelta
from pathlib import Path
import os

out = Path(os.environ["CAWO_OUTPUT"])
post = Path(os.environ["CAWO_POST"])
day = datetime(2015, 2, 1)
end = datetime(2015, 2, 28)
total_ocean2d = 0
while day <= end:
    tag = day.strftime("%Y%m%d")
    his = sorted((out / f"f{tag}").glob("cawo_g2.8.0_his_*_12_*.nc"))
    o2d = sorted((post / "ocean2d" / f"f{tag}").glob("*.nc"))
    total_ocean2d += len(o2d)
    print(tag, f"his={len(his)} ocean2d={len(o2d)}")
    if len(his) < 24:
        raise SystemExit(f"{tag}: only {len(his)} history files")
    if len(o2d) != 8:
        raise SystemExit(f"{tag}: ocean2d count {len(o2d)} != 8")
    day += timedelta(days=1)
print("ocean2d_total", total_ocean2d)
PY

for tag in 20150201 20150214 20150228; do
  his=$(ls "${FT2_OUT}/f${tag}"/cawo_g2.8.0_his_*_12_00002.nc)
  ncdump -h "${his}" | grep -q "Pwave_bot" || die "Pwave_bot missing in ${his}"
  echo "Pwave_bot OK ${tag}"
  o2d=$(ls "${FT2_POST}/ocean2d/f${tag}"/*.nc | head -n 1)
  ncdump -h "${o2d}" | grep -q "sea_surface_wave_mean_period" \
    || die "sea_surface_wave_mean_period missing in ${o2d}"
  echo "sea_surface_wave_mean_period OK ${tag}"
done
echo "STAGE_VERIFY_OK"

echo "FEB2015_TM01_CHAIN_OK"
banner "February 2015 TM01 rerun driver finished"
