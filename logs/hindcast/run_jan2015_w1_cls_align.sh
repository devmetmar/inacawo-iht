#!/bin/bash
# January 1-7, 2015 CLS-aligned rerun + pipelined parallel postprocess orchestrator.
# - Warm-starts 20150101..20150107 from f20141231 triad using patched no_ramp_tides/coawstM
# - Backs up any pre-existing raw/post outputs for f20150101..f20150107 before overwriting
# - After each day completes and passes TM01 gate, kicks parallel postprocess (--stage all --no-wait)
#   while the next hindcast day starts
# - Waits for exact CLS-aligned postprocess counts per day:
#   ocean2d=24 (hourly, NVARS=21), ocean3d=8, wrf2d=8 (3h ACCUM_PCP_TOT), wrf3d=8 (inacawo_hindcast_wrf3d_*)
# Invoked by run_jan2015_w1_cls_align.sbatch; do not run on the login node.
# Writable: ft2 only. CLS /scratch/cawohdcst is read-only (never written).
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="${IHT_JAN2015_W1_STAMP:-$(date -u +%Y%m%d_%H%M%S)}"
LOG="${IHT_JAN2015_W1_LOG:-${LOG_DIR}/jan2015_w1_cls_align_${STAMP}.log}"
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

nc_has_pwave_bot() {
  local f="$1" hdr
  [[ -f "${f}" ]] || return 1
  hdr=$(ncdump -h "${f}" 2>/dev/null) || return 1
  [[ "${hdr}" == *"Pwave_bot"* ]]
}

his_fully_tm01() {
  local day="$1"
  local first last
  first=$(ls "${FT2_OUT}/f${day}"/cawo_g2.8.0_his_*_12_00002.nc 2>/dev/null | head -n 1 || true)
  last=$(ls "${FT2_OUT}/f${day}"/cawo_g2.8.0_his_*_12_00025.nc 2>/dev/null | head -n 1 || true)
  [[ -n "${first}" && -n "${last}" ]] || return 1
  nc_has_pwave_bot "${first}" || return 1
  nc_has_pwave_bot "${last}" || return 1
}

safe_install_binary() {
  local dest="$1"
  local src="${MODEL_BIN}"
  local want="${NEW_MD5}"
  local cur
  if [[ -f "${dest}" ]]; then
    cur=$(md5sum "${dest}" | awk '{print $1}')
    if [[ "${cur}" == "${want}" ]]; then
      echo "[binary] skip ${dest} (md5 already ${want})"
      return 0
    fi
  fi
  cp -f "${src}" "${dest}.new"
  mv -f "${dest}.new" "${dest}"
  cur=$(md5sum "${dest}" | awk '{print $1}')
  [[ "${cur}" == "${want}" ]] || die "binary md5 ${cur} != ${want} after install to ${dest}"
  echo "[binary] installed ${dest} md5=${cur}"
}

kick_postprocess() {
  local start="$1"
  local end="$2"
  local tag="${start}"
  [[ "${start}" == "${end}" ]] || tag="${start}_${end}"
  local plog="${LOG_DIR}/post_kick_jan2015_${tag}_${STAMP}.log"
  banner "POSTPROCESS kick ${start}..${end} (--stage all --no-wait, detached)"
  echo "post_kick_log=${plog}"
  (
    set +e
    stdbuf -oL -eL bash "${WORK_BASE}/postprocess/run_postprocess.bash" \
      --start "${start}" --end "${end}" \
      --stage all \
      --no-wait \
      -v
    echo "POST_KICK_RC=$? ${start}..${end}"
  ) >>"${plog}" 2>&1 &
  POST_KICK_PIDS+=("$!")
  echo "POST_KICK_PID=$! range=${start}..${end}"
}

day_post_complete() {
  local day="$1"
  local n
  n=$(ls "${FT2_POST}/ocean2d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 24 ]] || return 1
  n=$(ls "${FT2_POST}/ocean3d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 8 ]] || return 1
  n=$(ls "${FT2_POST}/wrf2d/f${day}"/*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 8 ]] || return 1
  n=$(ls "${FT2_POST}/wrf3d/f${day}"/inacawo_hindcast_wrf3d_*.nc 2>/dev/null | wc -l)
  [[ "${n}" -eq 8 ]] || return 1
  return 0
}

wait_all_postprocess() {
  local day deadline now
  banner "STAGE wait-post: drain kick PIDs + Jan 1-7 CLS-aligned outputs"
  if [[ "${#POST_KICK_PIDS[@]}" -gt 0 ]]; then
    echo "waiting for ${#POST_KICK_PIDS[@]} post_kick shell(s): ${POST_KICK_PIDS[*]}"
    for pid in "${POST_KICK_PIDS[@]}"; do
      wait "${pid}" || echo "WARN: post_kick pid ${pid} exited non-zero (arrays may still run)"
    done
  fi
  deadline=$(( $(date +%s) + 12*3600 ))
  while true; do
    local missing=0
    day="${POST_START}"
    while [[ "${day}" -le "${POST_END}" ]]; do
      if ! day_post_complete "${day}"; then
        missing=$((missing + 1))
      fi
      day=$(date -d "${day} +1 day" +%Y%m%d)
    done
    echo "[wait-post] incomplete_days=${missing}/7 at $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    [[ "${missing}" -eq 0 ]] && break
    now=$(date +%s)
    [[ "${now}" -lt "${deadline}" ]] || die "postprocess wait timed out with ${missing} days incomplete"
    sleep 90
  done
  echo "STAGE_WAIT_POST_OK"
}

banner "January 1-7, 2015 CLS-aligned rerun driver start"
echo "log=${LOG}"
echo "host=$(hostname) job=${SLURM_JOB_ID:-none} partition=${SLURM_JOB_PARTITION:-none}"

cd "${WORK_BASE}"
set --
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

FT2_RUN="${CAWO_HINDCAST_RUN}"
FT2_OUT="${CAWO_OUTPUT}"
FT2_POST="${CAWO_POST}"
MODEL_BIN="${MODEL_BASE}/binaries/no_ramp_tides/coawstM"
PRIOR_DAY=20141231
RERUN_START=20150101
RERUN_END=20150107
POST_START=20150101
POST_END=20150107
NEW_MD5="e9a23c3f6b13aaf26c5fdec8e8ade2b1"
POST_KICK_PIDS=()
df_gate

[[ -f "${MODEL_BIN}" ]] || die "missing patched binary ${MODEL_BIN}"
bin_md5=$(md5sum "${MODEL_BIN}" | awk '{print $1}')
[[ "${bin_md5}" == "${NEW_MD5}" ]] || die "model binary md5 ${bin_md5} != ${NEW_MD5}"

# ---------------------------------------------------------------------------
# Stage 0a: verify prior triad f20141231
# ---------------------------------------------------------------------------
banner "STAGE triad: verify prior f${PRIOR_DAY}"
wrf_n=$(ls "${FT2_RUN}/f${PRIOR_DAY}/wrfrst_d01_2015-01-01_12:00:00_"* 2>/dev/null | wc -l)
swan_n=$(ls "${FT2_RUN}/f${PRIOR_DAY}/swan_rst.20150101.120000.dat"* 2>/dev/null | wc -l)
roms_rst="${FT2_OUT}/f${PRIOR_DAY}/cawo_g2.8.0_rst_${PRIOR_DAY}_12.nc"
[[ "${wrf_n}" -eq 5952 ]] || die "wrfrst count ${wrf_n} != 5952 under f${PRIOR_DAY}"
[[ "${swan_n}" -eq 672 ]] || die "swan_rst count ${swan_n} != 672 under f${PRIOR_DAY}"
day_complete "${PRIOR_DAY}" || die "prior ${PRIOR_DAY} missing full ROMS rst (${roms_rst})"
echo "prior triad OK wrfrst=${wrf_n} swan=${swan_n} roms=${roms_rst}"
echo "STAGE_TRIAD_OK"

# ---------------------------------------------------------------------------
# Stage 0b: refuse if HDCAST jobs already hold run dirs we will restage
# ---------------------------------------------------------------------------
banner "STAGE busy-check: no active HDCAST on f${RERUN_START}..f${RERUN_END}"
busy=$(squeue -u "${USER}" -h -o '%A %j %Z' 2>/dev/null \
  | awk '$3 ~ /\/f2015010[1-7]$/ {print}' || true)
if [[ -n "${busy}" ]]; then
  echo "${busy}"
  die "active jobs on rerun days — wait/scancel before starting"
fi
echo "BUSY_CHECK_OK"

# ---------------------------------------------------------------------------
# Stage 1: setup 20150101..20150107
# ---------------------------------------------------------------------------
banner "STAGE setup: run_hindcast ${RERUN_START}..${RERUN_END} --stage setup"
set +e
stdbuf -oL -eL bash "${WORK_BASE}/hindcast_run/run_hindcast.bash" \
  --start "${RERUN_START}" --end "${RERUN_END}" \
  --stage setup \
  -v
setup_rc=$?
set -e
if [[ "${setup_rc}" -ne 0 ]]; then
  echo "WARN: setup returned rc=${setup_rc}; continuing with safe binary repair + staged checks"
fi

banner "STAGE binary+nodelist: safe coawstM + nodelist for ${RERUN_START}..${RERUN_END}"
day="${RERUN_START}"
while [[ "${day}" -le "${RERUN_END}" ]]; do
  run="${FT2_RUN}/f${day}"
  [[ -d "${run}" ]] || die "missing run dir ${run}"
  safe_install_binary "${run}/coawstM"
  script="${run}/slurm_run_cawo_3way_hdcst.bash"
  [[ -f "${script}" ]] || die "missing ${script}"
  if ! grep -q 'nodelist=mdc\[372-557\]' "${script}"; then
    python3 - "${script}" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
text = p.read_text()
needle = "#SBATCH --partition=HDCAST\n"
line = "#SBATCH --nodelist=mdc[372-557]  # HPC racks 5-6 (iswr4+iswr5)\n"
if needle not in text:
    raise SystemExit(f"partition line missing in {p}")
if "nodelist=mdc[372-557]" not in text:
    p.write_text(text.replace(needle, needle + line, 1))
    print("nodelist injected", p)
else:
    print("nodelist ok", p)
PY
  else
    echo "nodelist ok ${day}"
  fi
  day=$(date -d "${day} +1 day" +%Y%m%d)
done

python3 - <<'PY'
from datetime import datetime, timedelta
from pathlib import Path
import hashlib
import os

root = Path(os.environ["CAWO_HINDCAST_RUN"])
out = Path(os.environ["CAWO_OUTPUT"])
new_md5 = "e9a23c3f6b13aaf26c5fdec8e8ade2b1"
day = datetime(2015, 1, 1)
end = datetime(2015, 1, 7)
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
# Stage 1b: backup pre-existing raw & post outputs for 20150101..20150107
# ---------------------------------------------------------------------------
banner "STAGE backup-outputs: archive pre-existing raw & post for ${RERUN_START}..${RERUN_END}"
day="${RERUN_START}"
while [[ "${day}" -le "${RERUN_END}" ]]; do
  out_dir="${FT2_OUT}/f${day}"
  if [[ -d "${out_dir}" ]] && compgen -G "${out_dir}/*" > /dev/null; then
    bak="${out_dir}.pre_cls_align_${STAMP}"
    echo "backing up raw ${out_dir} -> ${bak}"
    mv "${out_dir}" "${bak}"
  fi
  mkdir -p "${out_dir}"

  for prod in ocean2d ocean3d wrf2d wrf3d; do
    pdir="${FT2_POST}/${prod}/f${day}"
    if [[ -d "${pdir}" ]] && compgen -G "${pdir}/*" > /dev/null; then
      pbak="${pdir}.pre_cls_align_${STAMP}"
      echo "backing up post ${pdir} -> ${pbak}"
      mv "${pdir}" "${pbak}"
    fi
  done
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "BACKUP_OUTPUTS_OK"

# ---------------------------------------------------------------------------
# Stage 2: submit HDCAST one day at a time; kick postprocess as each finishes
# ---------------------------------------------------------------------------
banner "STAGE submit+post pipeline: ${RERUN_START}..${RERUN_END} (post overlaps next day)"
day="${RERUN_START}"
while [[ "${day}" -le "${RERUN_END}" ]]; do
  banner "HINDCAST day ${day}"
  stdbuf -oL -eL bash "${WORK_BASE}/hindcast_run/run_hindcast.bash" \
    --start "${day}" --end "${day}" \
    --stage submit \
    -v
  day_complete "${day}" || die "day ${day} incomplete after submit (no full ROMS rst)"
  his_fully_tm01 "${day}" || die "day ${day} history not fully TM01 after submit"
  echo "complete_tm01 ${day}"
  kick_postprocess "${day}" "${day}"
  df_gate
  day=$(date -d "${day} +1 day" +%Y%m%d)
done
echo "STAGE_SUBMIT_OK"

# ---------------------------------------------------------------------------
# Stage 3: wait for all kicked postprocess arrays to finish writing products
# ---------------------------------------------------------------------------
wait_all_postprocess
echo "STAGE_POSTPROCESS_OK"

# ---------------------------------------------------------------------------
# Stage 4: verification (raw TM01 + CLS-aligned postprocess counts & schema)
# ---------------------------------------------------------------------------
banner "STAGE verify: TM01 + CLS-aligned postprocess for 20150101..20150107"
python3 - <<'PY'
from datetime import datetime, timedelta
from pathlib import Path
import os

out = Path(os.environ["CAWO_OUTPUT"])
post = Path(os.environ["CAWO_POST"])
day = datetime(2015, 1, 1)
end = datetime(2015, 1, 7)
totals = {"ocean2d": 0, "ocean3d": 0, "wrf2d": 0, "wrf3d": 0}
expected = {"ocean2d": 24, "ocean3d": 8, "wrf2d": 8, "wrf3d": 8}

while day <= end:
    tag = day.strftime("%Y%m%d")
    his = sorted((out / f"f{tag}").glob("cawo_g2.8.0_his_*_12_*.nc"))
    if len(his) < 24:
        raise SystemExit(f"{tag}: only {len(his)} history files")
    counts = {}
    for prod, exp in expected.items():
        pat = "inacawo_hindcast_wrf3d_*.nc" if prod == "wrf3d" else "*.nc"
        files = sorted((post / prod / f"f{tag}").glob(pat))
        counts[prod] = len(files)
        totals[prod] += len(files)
        if len(files) != exp:
            raise SystemExit(f"{tag}: {prod} count {len(files)} != {exp}")
    print(tag, f"his={len(his)}", " ".join(f"{k}={v}" for k, v in counts.items()))
    day += timedelta(days=1)

print("TOTALS:", totals)
PY

for tag in 20150101 20150102 20150103 20150104 20150105 20150106 20150107; do
  his=$(ls "${FT2_OUT}/f${tag}"/cawo_g2.8.0_his_*_12_00002.nc)
  his_last=$(ls "${FT2_OUT}/f${tag}"/cawo_g2.8.0_his_*_12_00025.nc)
  nc_has_pwave_bot "${his}" || die "Pwave_bot missing in ${his}"
  nc_has_pwave_bot "${his_last}" || die "Pwave_bot missing in ${his_last}"

  o2d=$(ls "${FT2_POST}/ocean2d/f${tag}"/*.nc | head -n 1)
  o2d_hdr=$(ncdump -h "${o2d}" 2>/dev/null) || die "ncdump failed on ${o2d}"
  [[ "${o2d_hdr}" == *"sea_surface_wave_mean_period"* ]] || die "sea_surface_wave_mean_period missing in ${o2d}"
  [[ "${o2d_hdr}" != *"wind_sea_wlen"* ]] || die "unexpected wind_sea_wlen in ${o2d}"
  [[ "${o2d_hdr}" != *"prim_swell_wlen"* ]] || die "unexpected prim_swell_wlen in ${o2d}"

  w2d=$(ls "${FT2_POST}/wrf2d/f${tag}"/*.nc | head -n 1)
  w2d_hdr=$(ncdump -h "${w2d}" 2>/dev/null) || die "ncdump failed on ${w2d}"
  [[ "${w2d_hdr}" == *"ACCUM_PCP_TOT"* ]] || die "ACCUM_PCP_TOT missing in ${w2d}"
  [[ "${w2d_hdr}" == *'ACCUM_PCP_TOT:units = "mm"'* ]] || die "ACCUM_PCP_TOT units != mm in ${w2d}"
  echo "VERIFY_OK ${tag}"
done

echo "STAGE_VERIFY_OK"
echo "JAN2015_W1_CLS_ALIGN_OK"
banner "January 1-7, 2015 CLS-aligned rerun driver finished"
