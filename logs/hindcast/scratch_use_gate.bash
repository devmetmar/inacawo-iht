# Stop 2017-2025 input work if /scratch Use% >= 95.
# Source after a logger exists. Does not delete science products.

scratch_use_pct() {
  local use
  use="$(df -P /scratch 2>/dev/null | awk 'NR==2 {gsub("%","",$5); print $5}')"
  if [[ ! "${use}" =~ ^[0-9]+$ ]]; then
    echo ""
    return 1
  fi
  echo "${use}"
}

scratch_use_gate() {
  local use tries i
  tries="${IHT_SCRATCH_GATE_TRIES:-5}"
  for ((i = 1; i <= tries; i++)); do
    use="$(scratch_use_pct || true)"
    if [[ "${use}" =~ ^[0-9]+$ ]]; then
      echo "[scratch_use_gate] /scratch Use%=${use} stop_at=95"
      if [[ "${use}" -ge 95 ]]; then
        echo "SCRATCH_95_STOP"
        return 1
      fi
      return 0
    fi
    echo "[scratch_use_gate] df /scratch failed attempt ${i}/${tries}"
    sleep 2
  done
  echo "SCRATCH_GATE_UNAVAILABLE"
  return 1
}
