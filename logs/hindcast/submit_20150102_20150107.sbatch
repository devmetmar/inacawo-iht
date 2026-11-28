#!/bin/bash
#SBATCH --job-name=hc_jan2_7
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=2
#SBATCH --mem=4G
#SBATCH --time=06:00:00
#SBATCH --partition=DEV1
#SBATCH --output=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/submit_20150102_20150107_%j.out
#SBATCH --error=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/submit_20150102_20150107_%j.out

set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"
cd "${HOME}/inacawo-iht"
bash hindcast_run/run_hindcast.bash --start 20150102 --end 20150107 --stage submit
echo "SUBMIT_CHAIN_OK"
