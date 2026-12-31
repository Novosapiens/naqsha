# shellcheck shell=bash
# shellcheck disable=SC2310  # in this file a function's status is always the test
# machine-tool.sh: which copy of a tool Neev runs (#7679, decision 7679): the machine's own, the one
# on PATH, when its version is at least the one Neev pins; otherwise the pinned release, which the
# tool's gateway downloads into Neev's data folder. The one place that decides it, for the gateways of
# the tools that are installed on their own: lib/daaqiya.sh, lib/takshaq.sh, lib/chauqidaar.sh,
# lib/sampadaq.sh, lib/clash-watch.sh (Taqraar) and lib/jatayu.sh.
# Naqsha isn't one of them: Neev ships it (plugin/vendor/naqsha), so nothing is downloaded, and
# plugin/bin/naqsha is itself the naqsha on PATH.
#
#   machine_tool NAME PIN        the machine's own NAME when it is new enough, its path on stdout;
#                                fails when there is none, it is older than PIN, or it doesn't say a
#                                released version (a build from source says "dev")
#   machine_tool_version PROG    the version PROG's `version` command gives, x.y.z
# Each tool's own variable (NEEV_DAAQIYA, ...) comes before both copies: its gateway looks at it first.
[[ -n ${_NEEV_LIB_MACHINE_TOOL:-} ]] && return 0; _NEEV_LIB_MACHINE_TOOL=1
NEEV_ROOT=${NEEV_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}   # lib/neev.sh sets it; loaded alone, this plugin
# shellcheck source=SCRIPTDIR/version-compare.sh
. "${NEEV_ROOT}/lib/version-compare.sh"   # nv_newer

# The first line of the output is "<x.y.z>" or "<name> <x.y.z> ...". A version further on is another
# program's: "takshaq dev (contract 4, Woodpecker 3.12.0)" gives none.
MACHINE_TOOL_VERSION_RE='^([A-Za-z][A-Za-z_-]* )?v?([0-9]+\.[0-9]+\.[0-9]+)([[:space:]]|$)'

machine_tool_version() {
  local out
  out=$("$1" version </dev/null 2>/dev/null) || return 1
  [[ ${out%%$'\n'*} =~ ${MACHINE_TOOL_VERSION_RE} ]] || return 1
  printf '%s\n' "${BASH_REMATCH[2]}"
}

machine_tool() {
  local name=$1 pin=$2 prog have
  [[ -n ${pin} ]] || return 1
  prog=$(type -P -- "${name}") || return 1
  # A path that holds from any folder: PATH can name a folder by a relative path.
  [[ ${prog} == /* ]] || return 1
  have=$(machine_tool_version "${prog}") || return 1
  ! nv_newer "${pin}" "${have}" || return 1
  printf '%s\n' "${prog}"
}
