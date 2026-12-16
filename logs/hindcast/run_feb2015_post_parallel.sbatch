#!/bin/bash
#SBATCH --job-name=feb2015_post_par
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=2
#SBATCH --mem=4G
#SBATCH --time=24:00:00
#SBATCH --partition=DEV1
#SBATCH --output=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/feb2015_post_par_slurm_%j.out
#SBATCH --error=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/feb2015_post_par_slurm_%j.out

# Finish Feb 2015 postprocess with product stages in parallel.
# roms2d array 630272 may still be running; we only launch the remaining
# products here, then verify BMKG ocean2d mean period + day counts.
set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

WORK_BASE="${HOME}/inacawo-iht"
LOG_DIR="${WORK_BASE}/logs/hindcast"
STAMP="$(date -u +%Y%m%d_%H%M%S)"
LOG="${LOG_DIR}/feb2015_post_par_${STAMP}.log"
mkdir -p "${LOG_DIR}"
ln -sfn "${LOG}" "${LOG_DIR}/feb2015_post_par_latest.log"
exec > >(tee -a "${LOG}") 2>&1

echo "Unified log: ${LOG}"
echo "Slurm job: ${SLURM_JOB_ID:-none}"
cd "${WORK_BASE}"
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

echo "=== wait for existing roms2d array 630272 (if still active) ==="
while squeue -j 630272 -h 2>/dev/null | grep -q .; do
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] roms2d 630272 still in queue…"
  sleep 60
done
echo "roms2d 630272 drained (or absent)"

echo "=== submit roms3d + wrf2d + wrf3d in parallel (wait for all) ==="
stdbuf -oL -eL bash "${WORK_BASE}/postprocess/run_postprocess.bash" \
  --start 20150201 --end 20150228 \
  --stage roms3d,wrf2d,wrf3d \
  -v

FT2_OUT="${CAWO_OUTPUT}"
FT2_POST="${CAWO_POST}"

echo "=== verify Feb 2015 post products ==="
python3 - <<'PY'
from datetime import datetime, timedelta
from pathlib import Path
import os

out = Path(os.environ["CAWO_OUTPUT"])
post = Path(os.environ["CAWO_POST"])
day = datetime(2015, 2, 1)
end = datetime(2015, 2, 28)
while day <= end:
    tag = day.strftime("%Y%m%d")
    his = sorted((out / f"f{tag}").glob("cawo_g2.8.0_his_*_12_*.nc"))
    o2d = sorted((post / "ocean2d" / f"f{tag}").glob("*.nc"))
    print(tag, f"his={len(his)} ocean2d={len(o2d)}")
    if len(his) < 24:
        raise SystemExit(f"{tag}: only {len(his)} history files")
    if len(o2d) != 8:
        raise SystemExit(f"{tag}: ocean2d count {len(o2d)} != 8")
    day += timedelta(days=1)
PY

for tag in 20150201 20150214 20150223 20150224 20150228; do
  o2d=$(ls "${FT2_POST}/ocean2d/f${tag}"/*.nc | head -n 1)
  hdr=$(ncdump -h "${o2d}")
  [[ "${hdr}" == *"sea_surface_wave_mean_period"* ]] \
    || { echo "ERROR: mean period missing in ${o2d}"; exit 1; }
  echo "sea_surface_wave_mean_period OK ${tag}"
done

for prod in ocean3d wrf2d wrf3d; do
  n=$(ls -1d "${FT2_POST}/${prod}"/f201502* 2>/dev/null | wc -l)
  [[ "${n}" -eq 28 ]] || { echo "ERROR: ${prod} days=${n} want 28"; exit 1; }
  echo "${prod} day_dirs=28 OK"
done

echo "FEB2015_POST_PARALLEL_OK"
