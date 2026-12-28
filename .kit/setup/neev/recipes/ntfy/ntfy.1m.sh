#!/usr/bin/env bash
# <xbar.title>ntfy</xbar.title>
# <xbar.desc>Shows recent ntfy messages, counts unread ones and notifies on new ones.</xbar.desc>
# <xbar.dependencies>bash,curl,jq</xbar.dependencies>
#
# ntfy.1m.sh: the ntfy recipe's menu-bar viewer (#4041). One script in xbar's format, so SwiftBar
# and xbar (macOS), Argos (GNOME) and Kargos (KDE) all run it: no SwiftBar-only header or option.
# It polls every minute (the "1m" in the name), since Argos and Kargos can't stream:
# <server>/<topics>/json?poll=1&since=<since>. The title is 🔔 and the unread count; the menu lists
# the newest messages first (a click opens the message's link, or the topic's page), then Mark all
# read and Edit settings. Each message newer than the last run raises one desktop notification
# (osascript on macOS, notify-send on Linux); the first run notifies none, so old messages don't flood.
#
# Settings: ~/.config/ntfy-menubar/config (created empty on first run), shell lines:
#   NTFY_SERVER=https://ntfy.sh
#   NTFY_TOPICS=mytopic            # several: a,b,c
#   NTFY_SINCE=12h                 # how far back to show messages
#   NTFY_MAX=10                    # how many to list
#   NTFY_NOTIFY=1                  # 1 = a desktop notification for each new message
# The access token, for protected topics, is never in that file: it is read from the system
# keychain, service "ntfy" and account the server's address (macOS: security add-generic-password
# -s ntfy -a <server> -w <token>; Linux: secret-tool store --label=ntfy service ntfy server <server>).
# State: ~/.local/state/ntfy-menubar/ (read-until, notified-until: Unix times).
# NTFY_MENUBAR_OS names the system in place of `uname -s` (tests).

set -u
# Menu-bar apps start plugins with a short PATH: add Homebrew's folders, after what is there.
PATH="${PATH:-/usr/bin:/bin}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
LANG=${LANG:-en_US.UTF-8}
export PATH LANG

CONF_DIR="${XDG_CONFIG_HOME:-${HOME}/.config}/ntfy-menubar"
CONF="${CONF_DIR}/config"
STATE_DIR="${XDG_STATE_HOME:-${HOME}/.local/state}/ntfy-menubar"
mkdir -p "${CONF_DIR}" "${STATE_DIR}"

if [[ ! -f ${CONF} ]]; then
  cat >"${CONF}" <<'EOF'
NTFY_SERVER=https://ntfy.sh
NTFY_TOPICS=
NTFY_SINCE=12h
NTFY_MAX=10
NTFY_NOTIFY=1
EOF
fi
NTFY_SERVER="" NTFY_TOPICS="" NTFY_SINCE="" NTFY_MAX="" NTFY_NOTIFY=""
# shellcheck source=/dev/null # the person's own settings
. "${CONF}"
NTFY_SERVER="${NTFY_SERVER:-https://ntfy.sh}"
NTFY_SERVER="${NTFY_SERVER%/}"
: "${NTFY_SINCE:=12h}" "${NTFY_MAX:=10}" "${NTFY_NOTIFY:=1}"

READ_FILE="${STATE_DIR}/read-until"         # Unix time: everything up to here is read
NOTIFIED_FILE="${STATE_DIR}/notified-until" # Unix time: everything up to here was notified
here=$(cd "${0%/*}" && pwd) || here=.
SELF="${here}/${0##*/}"
OS="${NTFY_MENUBAR_OS:-$(uname -s || true)}"

# action <label> <arg>: a menu line whose click runs this script again with <arg>. SwiftBar and xbar
# take bash= and param1=. Argos runs bash= as the whole command; Kargos does too, and only with
# onclick=bash, which Argos ignores. So Linux gets one form both read.
action() {
  if [[ ${OS} == Darwin ]]; then
    echo "$1 | bash=\"${SELF}\" param1=$2 terminal=false refresh=true"
  else
    echo "$1 | bash='\"${SELF}\" $2' onclick=bash terminal=false refresh=true"
  fi
}

# clean <text>: one line with no | (it starts a menu line's options), at most 70 characters.
clean() {
  local s="${1//$'\n'/ }"
  s="${s//|/¦}"
  [[ ${#s} -le 70 ]] || s="${s:0:69}…"
  printf '%s' "${s}"
}

# notify <title> <body>: one desktop notification.
notify() {
  [[ ${NTFY_NOTIFY} == 1 ]] || return 0
  if [[ ${OS} == Darwin ]]; then
    osascript - "$1" "$2" >/dev/null 2>&1 <<'EOF' || true
on run argv
  display notification (item 2 of argv) with title (item 1 of argv)
end run
EOF
  elif command -v notify-send >/dev/null; then
    notify-send -a ntfy "$1" "$2" || true
  fi
}

# token: the access token from the system keychain, or nothing.
token() {
  if [[ ${OS} == Darwin ]]; then
    security find-generic-password -s ntfy -a "${NTFY_SERVER}" -w 2>/dev/null || true
  elif command -v secret-tool >/dev/null; then
    secret-tool lookup service ntfy server "${NTFY_SERVER}" 2>/dev/null || true
  fi
}

case "${1:-}" in
  read) date +%s >"${READ_FILE}"; exit 0 ;;
  config)
    if [[ ${OS} == Darwin ]]; then open -t "${CONF}"; else xdg-open "${CONF}"; fi
    exit 0 ;;
  *) ;;
esac

if [[ -z ${NTFY_TOPICS} ]]; then
  echo "🔔 ?"; echo "---"
  echo "No topic set"
  action "Edit settings…" config
  exit 0
fi
if ! command -v jq >/dev/null || ! command -v curl >/dev/null; then
  echo "🔔 !"; echo "---"; echo "Install curl and jq to use this plugin"; exit 0
fi

# The token goes to curl on its standard input, as a header file, so it never shows in ps.
tok=$(token)
if ! raw=$(printf '%s' "${tok:+Authorization: Bearer ${tok}}" \
  | curl -sf --max-time 15 -H @- "${NTFY_SERVER}/${NTFY_TOPICS}/json?poll=1&since=${NTFY_SINCE}"); then
  echo "🔔 ⚠"; echo "---"; echo "Can't reach ${NTFY_SERVER}"
  action "Edit settings…" config
  exit 0
fi

# Newest first, one line each: time, topic, title, message, link, split by the unit separator (a
# tab would merge empty fields, such as a missing title).
msgs=$(printf '%s\n' "${raw}" | jq -r 'select(.event == "message")
  | [.time, .topic, (.title // ""), (.message // ""), (.click // "")]
  | map(tostring | gsub("[\u001f\n\r\t]"; " ")) | join("\u001f")' 2>/dev/null | sort -rn || true)

read_until=$(cat "${READ_FILE}" 2>/dev/null) || read_until=0
if [[ -f ${NOTIFIED_FILE} ]]; then
  notified_until=$(cat "${NOTIFIED_FILE}")
else
  notified_until=$(date +%s) # the first run notifies nothing older
  echo "${notified_until}" >"${NOTIFIED_FILE}"
fi

unread=0 newest=0 lines=()
while IFS=$'\x1f' read -r t topic title msg click; do
  [[ -n ${t} ]] || continue
  [[ ${t} -le ${newest} ]] || newest=${t}
  [[ ${t} -le ${read_until} ]] || unread=$((unread + 1))
  [[ ${t} -le ${notified_until} ]] || notify "${title:-${topic}}" "${msg}"
  if [[ ${#lines[@]} -lt ${NTFY_MAX} ]]; then
    mark=""
    [[ ${t} -le ${read_until} ]] || mark="● "
    when=$(date -r "${t}" +%H:%M 2>/dev/null || date -d "@${t}" +%H:%M)
    text=$(clean "${title:+${title}: }${msg}")
    lines+=("${mark}${when}  ${text} | href=${click:-${NTFY_SERVER}/${topic}}")
  fi
done <<<"${msgs}"
[[ ${newest} -le ${notified_until} ]] || echo "${newest}" >"${NOTIFIED_FILE}"

if [[ ${unread} -gt 0 ]]; then echo "🔔 ${unread}"; else echo "🔔"; fi
echo "---"
if [[ ${#lines[@]} -eq 0 ]]; then
  echo "No messages in the last ${NTFY_SINCE}"
else
  printf '%s\n' "${lines[@]}"
fi
echo "---"
[[ ${unread} -eq 0 ]] || action "Mark all read" read
echo "Open ${NTFY_TOPICS%%,*} on the web | href=${NTFY_SERVER}/${NTFY_TOPICS%%,*}"
action "Edit settings…" config
