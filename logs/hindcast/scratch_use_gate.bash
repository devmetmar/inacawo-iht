# Stop 2017-2025 input work if /scratch Use% >= 95.
# Source after a logger exists. Does not delete science products.

scratch_use_pct() {
  df -P /scratch | awk 'NR==2 {gsub("%","",$5); print $5}'
}

scratch_use_gate() {
  local use
  use="$(scratch_use_pct)"
  echo "[scratch_use_gate] /scratch Use%=${use} stop_at=95"
  if [[ "${use}" -ge 95 ]]; then
    echo "SCRATCH_95_STOP"
    return 1
  fi
  return 0
}
