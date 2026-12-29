# /scratch gate for keep-all 2016 (do not prune 2015).
# Block only when filesystem Use% exceeds IHT_SCRATCH_USE_MAX (default 95).
# Remaining-days TiB budget is logged only; it does not stop the coupler.
# Returns 1 on block (callers must not require die()).

year_days_inclusive() {
  local start="$1"
  local end="${2:-${IHT_YEAR_END:-20161231}}"
  echo $(( ($(date -d "${end}" +%s) - $(date -d "${start}" +%s)) / 86400 + 1 ))
}

year_scratch_gate() {
  local remaining_days="${1:-0}"
  local max_pct="${IHT_SCRATCH_USE_MAX:-95}"
  local use_pct avail_t
  use_pct=$(df -P /scratch | awk 'NR==2 {gsub("%","",$5); print $5}')
  avail_t=$(df -B1 /scratch | awk 'NR==2 {printf "%d", $4/1024/1024/1024/1024}')
  if [[ ! "${use_pct}" =~ ^[0-9]+$ ]]; then
    echo "WARN: year_scratch_gate: could not parse Use% from df /scratch" >&2
    return 1
  fi
  echo "[year_scratch_gate] /scratch use_pct=${use_pct} max_pct=${max_pct} avail_TiB=${avail_t} remaining_days=${remaining_days} (keep 2015; stop only if use>${max_pct}%)"
  if [[ "${use_pct}" -gt "${max_pct}" ]]; then
    echo "WARN: year scratch gate: use ${use_pct}% > ${max_pct}% (keep 2015; will not delete)" >&2
    return 1
  fi
  return 0
}
