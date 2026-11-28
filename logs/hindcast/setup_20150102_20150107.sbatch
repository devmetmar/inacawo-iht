#!/bin/bash
#SBATCH --job-name=hc_setup_jan
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=4
#SBATCH --mem=8G
#SBATCH --time=01:30:00
#SBATCH --partition=DEV1
#SBATCH --output=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/setup_20150102_20150107_%j.out
#SBATCH --error=/home/cawohdcst_ft2/inacawo-iht/logs/hindcast/setup_20150102_20150107_%j.out

set -euo pipefail
export PATH="/usr/bin:/bin:${PATH:-}"
cd "${HOME}/inacawo-iht"
bash hindcast_run/run_hindcast.bash --start 20150102 --end 20150107 --stage setup

python3 - <<'PY'
from datetime import datetime, timedelta
from pathlib import Path

root = Path("/scratch/cawohdcst_ft2/inacawo-iht/cawo_hindcast_run")
out = Path("/scratch/cawohdcst_ft2/inacawo-iht/cawo_output")
day = datetime(2015, 1, 2)
end = datetime(2015, 1, 7)
while day <= end:
    tag = day.strftime("%Y%m%d")
    yest = (day - timedelta(days=1)).strftime("%Y%m%d")
    roms = (root / f"f{tag}" / "roms.in").read_text()
    wrf = (root / f"f{tag}" / "namelist.input").read_text()
    swan = (root / f"f{tag}" / "swan.in").read_text()
    ini = f"ININAME == {out}/f{yest}/cawo_g2.8.0_rst_{yest}_12.nc"
    hot = f"INITIAL HOTSTART MULTIPLE '../f{yest}/swan_rst.{tag}.120000.dat'"
    rst = f"RST_INNAME                          = '../f{yest}/wrfrst_d<domain>_<date>',"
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
