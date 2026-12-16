#!/bin/bash
#SBATCH --job-name=post2d_days
#SBATCH --array=0-365%9      # overridden by run_postprocess.bash --array=
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=8
#SBATCH --mem=32G
#SBATCH --time=02:00:00
#SBATCH --partition=HDCAST
#SBATCH --nodelist=mdc[372-557]  # HPC racks 5-6 (iswr4+iswr5)
#SBATCH --output=log/post2d_%A_%a.out


# InaCAWO portable env + hindcast conda
if [[ -f "${HOME}/inacawo-iht/setup_env.bash" ]]; then
  # shellcheck disable=SC1091
  source "${HOME}/inacawo-iht/setup_env.bash"
elif [[ -n "${WORK_BASE:-}" && -f "${WORK_BASE}/setup_env.bash" ]]; then
  # shellcheck disable=SC1091
  source "${WORK_BASE}/setup_env.bash"
else
  echo "ERROR: missing setup_env.bash" >&2
  exit 1
fi

########################################
# USER INPUT
########################################
# Dates from run_postprocess.bash (IHT_*_ISO) or fallback for manual sbatch
START_DATE="${IHT_START_DATE_ISO:-1995-01-01}"
END_DATE="${IHT_END_DATE_ISO:-1995-01-05}"

HIND_ROOT=$CAWO_OUTPUT
OUT_ROOT="$CAWO_POST/wrf2d"

POSTPROC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "${POSTPROC_DIR}/log"
export PYTHONPATH="${POSTPROC_DIR}${PYTHONPATH:+:${PYTHONPATH}}"

# ---- Manual flag: skip first 3-hourly file in EACH day? ----
# 0 = do NOT skip (process all 3-hourly files for each day)
# 1 = skip the first 3-hourly file for each day (to avoid overlap)
SKIP_FIRST_3H_INIT=1
########################################

TASK_ID=${SLURM_ARRAY_TASK_ID}

# Compute this task's date: START_DATE + TASK_ID days
RUN_DATE=$(date -d "${START_DATE} + ${TASK_ID} day" +%Y-%m-%d)

# If we have gone past END_DATE, this task has nothing to do
if [[ "$RUN_DATE" > "$END_DATE" ]]; then
    echo "TASK_ID $TASK_ID -> RUN_DATE $RUN_DATE > END_DATE $END_DATE. Nothing to do."
    exit 0
fi

echo "TASK_ID $TASK_ID processing date $RUN_DATE"

# Day folder name: fYYYYMMDD
DAYTAG=$(echo "$RUN_DATE" | tr -d '-')   # 1995-01-03 -> 19950103
DAYDIR="f${DAYTAG}"

IN_DAY_DIR="${HIND_ROOT}/${DAYDIR}"
OUT_DAY_DIR="${OUT_ROOT}/${DAYDIR}"

if [ ! -d "${IN_DAY_DIR}" ]; then
    echo "Input directory ${IN_DAY_DIR} does not exist, skipping."
    exit 0
fi

mkdir -p "${OUT_DAY_DIR}"

echo "Input dir:  ${IN_DAY_DIR}"
echo "Output dir: ${OUT_DAY_DIR}"

# Local flag for this day: start from SKIP_FIRST_3H_INIT
SKIP_FIRST_3H=${SKIP_FIRST_3H_INIT}

shopt -s nullglob
for INFILE in "${IN_DAY_DIR}"/wrfhtr_d01_*; do
    BASENAME=$(basename "$INFILE")         # wrfhtr_d01_1995-01-03_12:00:00
    TIMEPART=${BASENAME#wrfhtr_d01_}      # 1995-01-03_12:00:00

    # Extract hour: YYYY-MM-DD_HH:MM:SS -> HH at pos 12–13 (0-based index 11)
    HOUR=${TIMEPART:11:2}

    # Keep only 3-hourly files (00,03,06,...,21)
    if (( 10#$HOUR % 3 != 0 )); then
        continue
    fi

    # Optionally skip the first 3-hourly file in this day
    if (( SKIP_FIRST_3H == 1 )); then
        echo "Skipping first 3-hourly file for ${RUN_DATE}: ${INFILE}"
        SKIP_FIRST_3H=0
        continue
    fi

    OUTFILE="${OUT_DAY_DIR}/inacawo_hindcast_wrf2d_${TIMEPART}.nc"

    echo "Processing $INFILE -> $OUTFILE"

    python - << EOF
from post_wrf2d_xesmf import process_wrf2d_xesmf
from datetime import datetime, timedelta
import os

infile = "${INFILE}"
outfile = "${OUTFILE}"

bn = os.path.basename(infile)  # wrfhtr_d01_YYYY-MM-DD_HH:MM:SS
stamp = bn.replace("wrfhtr_d01_", "")
t = datetime.strptime(stamp, "%Y-%m-%d_%H:%M:%S")

tprev = t - timedelta(hours=3)
prev_name = f"wrfhtr_d01_{tprev.strftime('%Y-%m-%d_%H:%M:%S')}"
prev_infile = os.path.join(os.path.dirname(infile), prev_name)

process_wrf2d_xesmf(infile, outfile, prev_infile)
EOF

    STATUS=$?
    if [ $STATUS -ne 0 ]; then
        echo "ERROR: process_wrf2d_xesmf failed for ${INFILE} with status ${STATUS}"
        exit $STATUS
    fi
done

echo "Finished all 3-hourly 2D files for ${RUN_DATE}"
