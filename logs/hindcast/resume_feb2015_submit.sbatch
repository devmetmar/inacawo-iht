#!/bin/bash
#SBATCH --job-name=feb2015_resub
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=2
#SBATCH --mem=4G
#SBATCH --time=24:00:00
#SBATCH --partition=DEV1
#SBATCH --output=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/feb2015_cls_chain_latest.log
#SBATCH --error=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/feb2015_cls_chain_latest.log
#SBATCH --open-mode=append

set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"

LOG="${HOME}/inacawo-iht/logs/hindcast/feb2015_cls_chain_latest.log"
WORK_BASE="${HOME}/inacawo-iht"

banner() {
  echo
  echo "================================================================"
  echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"
  echo "================================================================"
}

banner "RESUME submit after 20150201 MPI fabric crash (job 612010)"
echo "appending to ${LOG}"
echo "host=$(hostname) job=${SLURM_JOB_ID:-none}"

cd "${WORK_BASE}"
# shellcheck disable=SC1091
source "${WORK_BASE}/setup_env.bash"

# Drop incomplete day-1 products from the crashed attempt (full rst is ~14G).
OUT1="${CAWO_OUTPUT}/f20150201"
RUN1="${CAWO_HINDCAST_RUN}/f20150201"
if [[ -f "${OUT1}/cawo_g2.8.0_rst_20150201_12.nc" ]]; then
  sz=$(stat -c%s "${OUT1}/cawo_g2.8.0_rst_20150201_12.nc")
  if [[ "${sz}" -lt 10000000000 ]]; then
    echo "removing incomplete ROMS rst (${sz} bytes)"
    rm -f "${OUT1}/cawo_g2.8.0_rst_20150201_12.nc"
  fi
fi
rm -f "${OUT1}"/cawo_g2.8.0_his_20150201_12_*.nc
rm -f "${RUN1}"/wrfrst_d01_2015-02-02_12:00:00_*
rm -f "${RUN1}"/swan_rst.20150202.120000.dat*
echo "cleaned partial f20150201 outputs"

banner "STAGE submit resume: 20150201..20150228"
stdbuf -oL -eL bash "${WORK_BASE}/hindcast_run/run_hindcast.bash" \
  --start 20150201 --end 20150228 \
  --stage submit \
  -v

echo "STAGE_SUBMIT_OK"

# Update findings (same as original driver end)
banner "STAGE findings: update warm-start report"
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
if needle in text:
    text = text.replace(needle, replacement, 1)
elif "20150201–20150228" in text:
    print("findings already mention Feb chain")
else:
    raise SystemExit("status needle missing and no prior Feb note")
text = text.replace(
    "| Deferred | `20150201` continuation is not submitted |",
    "| Done (reported) | ft2 warm start `20150201`–`20150228` from CLS `20150131`; see unified hindcast log |",
)
text = text.replace(
    "| Next | Operator decision to stage triad into ft2 and submit warm-start `20150201` |",
    "| Next | Operator decision on postprocess / inventory for February 2015 outputs |",
)
for token in ("/home/", "/scratch/", "period_2015"):
    if token in replacement:
        raise SystemExit(f"forbidden token {token}")
path.write_text(text)
print("updated", path)
PY

echo "FEB2015_CHAIN_OK"
banner "February 2015 CLS warm-start resume finished"
