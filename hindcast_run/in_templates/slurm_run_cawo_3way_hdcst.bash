#!/bin/bash
# Partition: submit_days.bash always passes --partition=${IHT_SLURM_PARTITION}
# (auto HDCAST→DEV1). Keep HDCAST here only as a manual-sbatch fallback for
# accounts that are allowed on HDCAST.
#SBATCH --partition=HDCAST
#SBATCH --job-name=HDCST-FT        #passed by script
#SBATCH --nodes=88                # production 88×96 (restgen DEV1-proven mlx/UCX recipe)
#SBATCH --ntasks-per-node=96
#SBATCH --exclusive
#SBATCH --time=02:00:00
#SBATCH --output=log_run_%j.out
#SBATCH --export=ALL
# Full node RAM (RealMemory≈251 GiB). --mem=230G OOMs: peak MaxRSS ~242 GiB → SIGKILL.
#SBATCH --mem=0
#SBATCH --requeue
# Soft-stop: watchdog ends the job soon after ROMS/TOMS: DONE (see launch below).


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

set -x

date

source $COAWST_ENV
source /etc/profile.d/modules.sh
module purge
module load compiler/2022.0.2 mpi/2021.5.1
module list

which mpiexec
which mpirun

# set -x
env | grep SLURM

pwd

ulimit -c unlimited
ulimit -a
##limit memoryuse unlimited
##limit stacksize unlimited

# OpenMP settings
export OMP_NUM_THREADS=1

# Drop conda/mpich libfabric from the loader path — it conflicts with Intel MPI
# (hindcast env ships libfabric.so + libmpich.so).
if [[ -n "${LD_LIBRARY_PATH:-}" ]]; then
  _ld_clean=""
  IFS=':' read -r -a _ld_parts <<< "${LD_LIBRARY_PATH}"
  for _p in "${_ld_parts[@]}"; do
    [[ -z "${_p}" ]] && continue
    case "${_p}" in
      *miniforge*|*/envs/hindcast*|*conda*) continue ;;
    esac
    _ld_clean="${_ld_clean:+${_ld_clean}:}${_p}"
  done
  export LD_LIBRARY_PATH="${_ld_clean}"
  unset _ld_clean _ld_parts _p
fi

# Ensure NetCDF ($LIBDEP) is visible; do not force I_MPI_OFI_LIBRARY_INTERNAL /
# FI_PROVIDER_PATH here — that combo with verbs@88 triggered forrtl overflows
# (562324+). Job 562296 (verbs, no those pins) reached START_EM before PLD.
if [[ -z "${I_MPI_ROOT:-}" ]]; then
  echo "ERROR: I_MPI_ROOT unset after module load mpi" >&2
  exit 1
fi
if [[ -n "${LIBDEP:-}" ]]; then
  case ":${LD_LIBRARY_PATH:-}:" in
    *":${LIBDEP}:"*) ;;
    *) export LD_LIBRARY_PATH="${LD_LIBRARY_PATH:+${LD_LIBRARY_PATH}:}${LIBDEP}" ;;
  esac
fi

# Clear conflicting fabric knobs; fabric block below sets the ones we want.
unset I_MPI_HYDRA_IFACE FI_MLX_TLS I_MPI_OFI_PROVIDER FI_PROVIDER UCX_TLS \
  FI_VERBS_IFACE I_MPI_FALLBACK || true

# Preflight: refuse conda/mpich fabric leakage into coawstM
_bad_ld="$(ldd ./coawstM 2>/dev/null | grep -E 'miniforge|/envs/hindcast|libmpich|conda' || true)"
if [[ -n "${_bad_ld}" ]]; then
  echo "ERROR: coawstM resolves poisoned libs:" >&2
  echo "${_bad_ld}" >&2
  exit 1
fi
echo "[hindcast-mpi] ldd preflight OK (no conda/mpich)"
ldd ./coawstM 2>/dev/null | grep -E 'libmpi\.so|libfabric|libnetcdf' || true
unset _bad_ld

# Intel MPI fabrics — default matches restgen_production oper 88×96 template
# (proven on DEV1: mlx + UCX_TLS=all, I_MPI_OFI_LIBRARY_INTERNAL=0, NO FI_MLX_TLS).
# Source: restgen_production/scripts/cawo_analy/slurm_cawo_3wrsp_*88x96.template.bash
# Override experiments: IHT_DEV1_FABRIC=verbs|mlx_dc
_part="${SLURM_JOB_PARTITION:-${IHT_SLURM_PARTITION:-unknown}}"
_dev1_fab="${IHT_DEV1_FABRIC:-restgen}"

_iht_fabric_restgen() {
  echo "[hindcast-mpi] partition=${_part} → fabric=restgen-mlx (UCX_TLS=all, OFI_INTERNAL=0)"
  # UCX (keep restgen typo UCX_NET_DEVICESi for bit-identical env)
  export UCX_NET_DEVICESi=mlx5_0:1
  export UCX_NET_DEVICES=mlx5_0:1
  export UCX_IB_ADDR_TYPE=ib_global
  export UCX_TLS=all
  export UCX_IB_RC_TM_ENABLE=y
  export UCX_RC_MLX5_TM_ENABLE=y
  export UCX_IB_PCI_RELAXED_ORDERING=off
  export UCX_PROTO_ENABLE=n
  # Intel MPI / libfabric
  export I_MPI_FABRICS=shm:ofi
  export FI_PROVIDER=mlx
  export I_MPI_OFI_PROVIDER=mlx
  export FI_VERBS_IFACE=ib0
  export I_MPI_OFI_LIBRARY_INTERNAL=0
  export I_MPI_SHM=clx_avx2
  export I_MPI_MALLOC=1
  export I_MPI_SHM_HEAP=1
  export I_MPI_FALLBACK=0
  export I_MPI_HYDRA_IFACE=ib0
  export I_MPI_HYDRA_PMI_CONNECT=alltoall
  # FI_MLX_TLS intentionally unset (restgen comments it out; dc AV fails on DEV1)
  unset FI_MLX_TLS || true
  export I_MPI_HYDRA_BRANCH_COUNT=-1
  export I_MPI_EXTRA_FILESYSTEM=on
  export I_MPI_EXTRA_FILESYSTEM_FORCE=lustre
}

case "${_dev1_fab}" in
  restgen|"")
    _iht_fabric_restgen
    ;;
  verbs)
    echo "[hindcast-mpi] partition=${_part} → fabric=verbs (override)"
    export I_MPI_FABRICS=shm:ofi
    export I_MPI_SHM=clx_avx2
    export I_MPI_MALLOC=1
    export I_MPI_SHM_HEAP=1
    export I_MPI_HYDRA_PMI_CONNECT=alltoall
    export I_MPI_HYDRA_BRANCH_COUNT=4
    export FI_PROVIDER=verbs
    ;;
  mlx_dc)
    echo "[hindcast-mpi] partition=${_part} → fabric=mlx + FI_MLX_TLS=dc (may AV-fail on DEV1)"
    export I_MPI_FABRICS=shm:ofi
    export FI_PROVIDER=mlx
    export I_MPI_OFI_PROVIDER=mlx
    export I_MPI_HYDRA_IFACE=ib0
    export FI_MLX_TLS=dc,dc_x,shm,self
    export I_MPI_OFI_LIBRARY_INTERNAL=0
    ;;
  *)
    echo "ERROR: unknown IHT_DEV1_FABRIC=${_dev1_fab} (use restgen|verbs|mlx_dc)" >&2
    exit 2
    ;;
esac
unset _dev1_fab

export KMP_AFFINITY=verbose

# Disable Slurm CPU binding
export SLURM_CPU_BIND=NONE

# ---------------------------------------------------------------------------
# Rank placement. Rank counts, order and tiling never change (they come from
# coupling_cawo.in); only the node and core of each rank does.
#   spread  every node carries a share of ROMS, SWAN and WRF (default)
#   packed  96 ranks per node in rank order (IHT_LAYOUT=packed)
# ---------------------------------------------------------------------------
_layout="${IHT_LAYOUT:-spread}"
case "${_layout}" in spread|packed) ;; *) echo "ERROR: unknown IHT_LAYOUT=${_layout} (use spread|packed)" >&2; exit 2 ;; esac
_nn() { awk -F= -v k="$1" '$1 ~ "^[ \t]*"k"[ \t]*$" {print $2+0; exit}' ./coupling_cawo.in; }
_n_ocn="$(_nn NnodesOCN)"; _n_wav="$(_nn NnodesWAV)"; _n_atm="$(_nn NnodesATM)"
_NP=$(( _n_ocn + _n_wav + _n_atm ))
_hosts=./hostfile.${SLURM_JOBID}
nodeset -e $SLURM_NODELIST | tr ' ' '\n' > "${_hosts}"
_nhost="$(wc -l < "${_hosts}")"
_PPN=96
# First rank on each 3-core L3 group, then the remaining two cores.
_l3_pins="$(seq -s, 0 3 93),$(for c in $(seq 0 3 93); do printf '%d,%d,' $((c+1)) $((c+2)); done)"
_l3_pins="${_l3_pins%,}"
_place=(-ppn "${_PPN}" -hostfile "${_hosts}")
if [[ "${_layout}" != packed ]]; then
  awk -v O="${_n_ocn}" -v W="${_n_wav}" -v A="${_n_atm}" '
    function share(t,n,i) { return int(t/n) + (i < t%n ? 1 : 0) }
    { h[NR-1]=$1 }
    END {
      n=NR
      for(i=0;i<n;i++){o[i]=share(O,n,i); w[i]=share(W,n,i); free+=96-o[i]-w[i]}
      if (free<A) exit 3
      for(i=0;i<n;i++){a[i]=96-o[i]-w[i]}
      for(i=n-1;free>A;i=(i+n-1)%n){a[i]--; free--}
      for(i=0;i<n;i++) if(o[i]) print h[i]":"o[i]
      for(i=0;i<n;i++) if(w[i]) print h[i]":"w[i]
      for(i=0;i<n;i++) if(a[i]) print h[i]":"a[i]
    }' "${_hosts}" > "./machinefile.${SLURM_JOBID}" \
    || { echo "ERROR: layout ${_layout} does not fit ${_nhost} nodes" >&2; exit 2; }
  [[ "$(awk -F: '{s+=$2} END{print s}' "./machinefile.${SLURM_JOBID}")" -eq "${_NP}" ]] \
    || { echo "ERROR: machinefile rank total is not ${_NP}" >&2; exit 2; }
  export I_MPI_PIN_PROCESSOR_LIST="${_l3_pins}"
  _place=(-machinefile "./machinefile.${SLURM_JOBID}")
fi
echo "[hindcast-mpi] layout=${_layout} np=${_NP} nodes=${_nhost} (OCN=${_n_ocn} WAV=${_n_wav} ATM=${_n_atm})"

# ---------------------------------------------------------------------------
# Final products of this day
# ---------------------------------------------------------------------------
_nl() { awk -F= -v k="$1" '$1 ~ "^[ \t]*"k"[ \t]*$" {gsub(/[ \t,"\047]/,"",$2); print $2; exit}' ./namelist.input; }
_end="$(_nl end_year)-$(_nl end_month)-$(_nl end_day)_$(_nl end_hour):00:00"
_end_prev="$(date -u -d "${_end/_/ } UTC -1 hour" +%Y-%m-%d_%H:%M:%S)"
_n_wrfrst=$(( $(_nl nproc_x) * $(_nl nproc_y) ))
_roms_rst="$(awk '$1=="RSTNAME" && $2=="==" {print $3; exit}' roms.in)"
_out_dir="$(dirname "${_roms_rst}")"
_swan_rst="$(sed -n "s/^RESTART '\([^']*\)'.*/\1/p" swan.in | head -1)"
if [[ -z "${_roms_rst}" || -z "${_swan_rst}" || "${_n_wrfrst}" -le 0 ]]; then
  echo "ERROR: cannot read the expected products from the input files" >&2
  exit 2
fi
_t_launch=$(date +%s)
_new() { [[ -s "$1" && "$(stat -c %Y "$1")" -ge "${_t_launch}" ]]; }
_quiet() { [[ $(( $(date +%s) - $(stat -c %Y "$1") )) -ge 10 ]]; }
_size() { stat -c %s "$1" 2>/dev/null || echo 0; }
# The few large files, checked while the model is still up: ROMS restart and the
# last wrfout, wrfhtr and wrfplev. WRF reports success before its I/O servers
# finish wrfout. Prints what is not complete yet.
_large_missing() {
  local f p
  _new "${_roms_rst}" && _quiet "${_roms_rst}" || echo "ROMS restart"
  for f in wrfhtr wrfplev; do
    p="${_out_dir}/${f}_d01_${_end_prev}"; f="${_out_dir}/${f}_d01_${_end}"
    _new "${f}" && _quiet "${f}" && [[ "$(_size "${f}")" -eq "$(_size "${p}")" ]] || echo "$(basename "${f}")"
  done
  f="wrfout_d01_${_end}"
  p="$(find . -maxdepth 1 -name 'wrfout_d01_*' -newermt "@${_t_launch}" -printf '%s\n' | sort -n | tail -1)"
  _new "${f}" && _quiet "${f}" && [[ "$(_size "${f}")" -eq "${p:-0}" ]] || echo "${f}"
}
# The thousands of restart tiles, counted only after the model processes are
# gone (the same search took minutes while they were alive). $1 = time of the
# stop: a tile written within 10 s before it may have been cut off.
_tiles_missing() {
  local kind pat want n last
  for kind in wrfrst SWAN; do
    if [[ "${kind}" == wrfrst ]]; then pat="wrfrst_d01_${_end}_*"; want="${_n_wrfrst}"
    else pat="${_swan_rst}-*"; want="${_n_wav}"; fi
    read -r n last < <(find . -maxdepth 1 -name "${pat}" -size +0 -newermt "@${_t_launch}" -printf '%T@\n' \
      | awk '{n++; if ($1>m) m=$1} END {printf "%d %d\n", n, m}')
    [[ "${n}" -eq "${want}" ]] || echo "${kind} restart ${n}/${want}"
    [[ "${last}" -le $(( $1 - 10 )) ]] || echo "${kind} restart still being written at the stop"
  done
}

# One stdout and one stderr file per node. Sending ~1.7 M lines a day through
# mpiexec into this log delayed the completion message by up to 20 minutes.
# The restart count keeps a requeued job from reading the previous attempt's logs.
_mlog="model_logs_${SLURM_JOBID}_${SLURM_RESTART_COUNT:-0}"
mkdir -p "${_mlog}"
_seen() { tail -q -c 262144 "${_mlog}"/*.out "${_mlog}"/*.err 2>/dev/null | grep -aqF "$1"; }
_wait_sec="${IHT_MODEL_WRF_WAIT_SEC:-600}"
_grace="${IHT_MODEL_DONE_GRACE_SEC:-10}"
_poll="${IHT_MODEL_DONE_POLL_SEC:-5}"

_iht_kill_mpi_tree() {
  local pid="$1" _i
  kill -0 "${pid}" 2>/dev/null || return 0
  echo "[hindcast-mpi] terminating mpiexec pid=${pid}"
  kill -TERM "${pid}" 2>/dev/null || true
  for _i in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "${pid}" 2>/dev/null || return 0
    sleep 1
  done
  pkill -KILL -P "${pid}" 2>/dev/null || true
  kill -KILL "${pid}" 2>/dev/null || true
}

set +e
set +x
"${IHT_MPIEXEC:-mpiexec.hydra}" -bootstrap slurm -np "${_NP}" "${_place[@]}" \
  -outfile-pattern "${_mlog}/%h.out" -errfile-pattern "${_mlog}/%h.err" \
  ./coawstM ./coupling_cawo.in &
_mpi_pid=$!
echo "[hindcast-mpi] mpiexec pid=${_mpi_pid}; model output in $(pwd)/${_mlog}/"

_roms_t=0; _wrf=0; _ready=0
while :; do
  _alive=1; kill -0 "${_mpi_pid}" 2>/dev/null || _alive=0
  if [[ "${_roms_t}" -eq 0 ]] && _seen 'ROMS/TOMS: DONE'; then
    _roms_t=$(date +%s); echo "[hindcast-mpi] ocean finished $(date -u +%FT%TZ)"
  fi
  if [[ "${_wrf}" -eq 0 ]] && _seen 'wrf: SUCCESS COMPLETE WRF'; then
    _wrf=1; echo "[hindcast-mpi] atmosphere finished $(date -u +%FT%TZ)"
  fi
  if [[ "${_roms_t}" -gt 0 && "${_wrf}" -eq 1 ]]; then
    [[ -z "$(_large_missing)" ]] && { _ready=1; break; }
  fi
  if [[ "${_alive}" -eq 0 ]]; then
    # A file finished seconds ago is not "quiet" yet, so look once more.
    [[ "${_roms_t}" -gt 0 && "${_wrf}" -eq 1 ]] && { sleep 11; [[ -z "$(_large_missing)" ]] && _ready=1; }
    break
  fi
  if [[ "${_roms_t}" -gt 0 && $(( $(date +%s) - _roms_t )) -ge "${_wait_sec}" ]]; then
    if [[ -z "$(_large_missing)" ]]; then
      echo "[hindcast-mpi] large final files present, WRF closing message never seen"
      _ready=1
    else
      echo "[hindcast-mpi] not complete ${_wait_sec}s after the ocean finished"
    fi
    break
  fi
  sleep "${_poll}"
done

_t_stop=$(date +%s)
[[ "${_ready}" -eq 1 ]] && sleep "${_grace}" && _t_stop=$(date +%s)
_iht_kill_mpi_tree "${_mpi_pid}"
wait "${_mpi_pid}"; _rc=$?
_miss="$(_large_missing; _tiles_missing "${_t_stop}")"
echo "[hindcast-mpi] restart tiles counted $(date -u +%FT%TZ)"
if [[ "${_ready}" -eq 1 && -z "${_miss}" ]]; then
  # submit_days.bash looks for this text and cancels the job when it sees it.
  echo "[hindcast-mpi] ROMS/TOMS: DONE, all final files verified $(date -u +%FT%TZ)"
  date
  exit 0
fi
[[ "${_rc}" -eq 0 ]] && _rc=1
echo "[hindcast-mpi] FAILED rc=${_rc}; missing: ${_miss//$'\n'/, }"
for _f in $(ls -t "${_mlog}"/*.err "${_mlog}"/*.out 2>/dev/null | head -4); do
  echo "--- ${_f}"; tail -n 15 "${_f}"
done | sed 's/ROMS\/TOMS: DONE/ROMS-TOMS finished/'
grep -alE 'SIGSEGV|forrtl|BAD TERMINATION|Blowing-up' "${_mlog}"/* 2>/dev/null | head -5
date
exit "${_rc}"
