# shellcheck shell=bash
# shellcheck disable=SC2310  # in this file a function's status is always the test
# brew-tool.sh: how a project's setup asks Homebrew for another tool (#7988), for the kit's step
# that installs one (setup/needs-tool) and the update of the project's own tool (setup/setup-update).
# What only a person may decide is never done for them: trusting a tap (brew trust), signing in to
# GitHub, and installing Homebrew itself. brew_tool_yours says each as "Your turn: <what>", with the
# command on the next line, which the served Setup page shows as the person's (setup/setup-serve).
# It needs only bash and jq, and brew where it is used: no Neev, git repo or gh.
[[ -n ${_NEEV_LIB_BREW_TOOL:-} ]] && return 0; _NEEV_LIB_BREW_TOOL=1

# shellcheck disable=SC2034 # read by setup/needs-tool
BREW_TOOL_FORMULA_RE='^([A-Za-z0-9_-]+/[A-Za-z0-9._-]+/)?[A-Za-z0-9][A-Za-z0-9._+@-]*$'

# brew_tool_yours WHAT [COMMAND]: something only the person can do, on stderr.
brew_tool_yours() {
  echo "Your turn: $1" >&2
  [[ -z ${2:-} ]] || printf '  %s\n' "$2" >&2
}

# brew_tool_find: brew's path, on stdout: the one on PATH, else where Homebrew puts it. BREW_TOOL_PLACES
# (colon-separated) replaces those places, for tests.
brew_tool_find() {
  local b places
  if b=$(type -P brew); then printf '%s\n' "${b}"; return 0; fi
  IFS=: read -ra places <<<"${BREW_TOOL_PLACES:-/opt/homebrew/bin:/usr/local/bin:/home/linuxbrew/.linuxbrew/bin}"
  for b in "${places[@]}"; do
    [[ ! -x ${b}/brew ]] || { printf '%s\n' "${b}/brew"; return 0; }
  done
  return 1
}

# brew_tool_tap FORMULA: the tap of a full name (owner/tap/name), or nothing for Homebrew's own.
brew_tool_tap() { [[ $1 != */*/* || $1 == homebrew/core/* ]] || printf '%s\n' "${1%/*}"; }

# brew_tool_trusted BREW FORMULA: the person trusts the formula or its tap, or needn't: it is
# Homebrew's own, or this Homebrew has no trust command.
brew_tool_trusted() {
  local tap list
  tap=$(brew_tool_tap "$2")
  [[ -n ${tap} ]] || return 0
  list=$("$1" trust --json=v1 2>/dev/null) || return 0
  jq -e --arg t "${tap}" --arg f "$2" '((.taps // []) | map(ascii_downcase) | index($t | ascii_downcase))
    or ((.formulae // []) | map(ascii_downcase) | index($f | ascii_downcase))' <<<"${list}" >/dev/null 2>&1
}

# brew_tool_has BREW FORMULA: Homebrew installed the formula.
brew_tool_has() { "$1" list --formula --versions "$2" >/dev/null 2>&1; }

# brew_tool_run BREW install|upgrade FORMULA: runs it, its words shown as they come. The old version
# stays on the disk until Homebrew's next cleanup, as a setup may be running from it. Fails with
# what the person has to do when the tap isn't trusted or GitHub refused the download.
brew_tool_run() {
  local brew=$1 what=$2 formula=$3 tap said rc=0
  tap=$(brew_tool_tap "${formula}")
  if ! brew_tool_trusted "${brew}" "${formula}"; then
    brew_tool_yours "Homebrew asks you to trust ${tap} before it installs from it. If you do, run this, then set up again:" "brew trust --tap ${tap}"
    return 3
  fi
  said=$(mktemp "${TMPDIR:-/tmp}/brew-tool.XXXXXX") || return 1
  echo "brew ${what} ${formula}"
  (
    set -o pipefail
    HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_COLOR=1 GIT_TERMINAL_PROMPT=0 \
      "${brew}" "${what}" --formula "${formula}" 2>&1 | tee "${said}"
  ) || rc=1
  if (( rc != 0 )) && grep -qiE 'gh auth login|could not read username|authentication failed|repository .*not found|terminal prompts disabled' "${said}"; then
    brew_tool_yours "GitHub refused the download, as its repo is private. Sign in with an account that can read it, then set up again:" \
      "gh auth login && gh auth setup-git"
    rc=3
  fi
  rm -f "${said}"
  return "${rc}"
}
