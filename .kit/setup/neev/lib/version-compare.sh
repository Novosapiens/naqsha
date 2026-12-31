# shellcheck shell=bash
# Compares two plugin versions, for session start's version line (lib/version-line.sh) and
# neev-doctor (lib/doctor.sh). Its own file so neither has to load the other's (#3953).
[[ -n ${_NEEV_LIB_VERSION_COMPARE:-} ]] && return 0; _NEEV_LIB_VERSION_COMPARE=1

# nv_newer <a> <b>: a's version is newer than b's (dot-separated numbers; a suffix is ignored).
nv_newer() {
  local -a a b
  local i x y
  IFS=. read -ra a <<<"${1%%[-+]*}"
  IFS=. read -ra b <<<"${2%%[-+]*}"
  for i in 0 1 2; do
    x=${a[i]:-0} y=${b[i]:-0}
    [[ ${x} =~ ^[0-9]+$ && ${y} =~ ^[0-9]+$ ]] || return 1
    ((10#${x} > 10#${y})) && return 0
    ((10#${x} < 10#${y})) && return 1
  done
  return 1
}
