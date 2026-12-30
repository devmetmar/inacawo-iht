# Resume helpers: skip days whose products are already valid.

_iht_real_products_ok() {
  local real_dir="$1"
  local n
  for n in wrfinput_d01 wrfbdy_d01 wrflowinp_d01; do
    [[ -f "${real_dir}/${n}" && ! -L "${real_dir}/${n}" ]] || return 1
  done
}

_iht_wps_day_done_or_real() {
  local daydir="$1"
  local step="$2"
  if _iht_real_products_ok "${daydir}/real"; then
    return 0
  fi
  case "${step}" in
    ungrib)
      compgen -G "${daydir}/ungrib/FILE:*" >/dev/null
      ;;
    metgrid)
      compgen -G "${daydir}/metgrid/met_em.d01*" >/dev/null
      ;;
    *)
      return 1
      ;;
  esac
}

_iht_swan_products_ok() {
  local d="$1"
  [[ -d "${d}" ]] || return 1
  [[ "$(ls "${d}" | wc -l)" -eq 340 ]]
}

_iht_roms_products_ok() {
  local g="$1"
  [[ -f "${g}/ocean_clm.nc" && -f "${g}/ocean_bry.nc" ]]
}
