# Year-aware /scratch budget for keep-all 2016 (do not prune 2015).
# Source after die() is defined. Formula: ceil(remaining_days * GiB/day / 1024) + residual.
# Defaults: IHT_GIB_PER_DAY=410, MIN_SCRATCH_TIB=40, IHT_YEAR_END=20161231.

year_days_inclusive() {
  local start="$1"
  local end="${2:-${IHT_YEAR_END:-20161231}}"
  echo $(( ($(date -d "${end}" +%s) - $(date -d "${start}" +%s)) / 86400 + 1 ))
}

year_scratch_gate() {
  local remaining_days="$1"
  local gib_per_day="${IHT_GIB_PER_DAY:-410}"
  local min_t="${MIN_SCRATCH_TIB:-40}"
  local avail_t need_t
  [[ "${remaining_days}" =~ ^[0-9]+$ ]] || die "year_scratch_gate: bad remaining_days=${remaining_days}"
  avail_t=$(df -B1 /scratch | awk 'NR==2 {printf "%d", $4/1024/1024/1024/1024}')
  need_t=$(( (remaining_days * gib_per_day + 1023) / 1024 + min_t ))
  echo "[year_scratch_gate] avail_TiB=${avail_t} remaining_days=${remaining_days} gib_per_day=${gib_per_day} residual_TiB=${min_t} need_TiB=${need_t}"
  [[ "${avail_t}" -ge "${need_t}" ]] || die "year scratch gate: avail ${avail_t} TiB < need ${need_t} TiB (keep 2015; abort rather than delete)"
}
