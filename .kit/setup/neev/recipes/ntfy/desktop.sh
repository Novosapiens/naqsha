#!/usr/bin/env bash
# desktop.sh: the ntfy recipe's desktop step (#4041), run by its Taskfile's ntfy:desktop tasks.
# It sets up the menu-bar viewer, ntfy.1m.sh next to this script, for SwiftBar (macOS), Argos (GNOME)
# or Kargos (KDE), the menu-bar apps that run xbar-style plugins.
#   desktop.sh app                         a menu-bar app is installed
#   desktop.sh folder                      SwiftBar or Argos is, with a plugin folder to link into
#   desktop.sh install <server> <topics>   copy the viewer, write its settings, link it into the app's folder
#   desktop.sh linked <server> <topics>    install is done: the copy is the recipe's, its settings name
#                                          the server and topics, and the folder has an entry, if there is one
#   desktop.sh kargos                      Kargos runs the copy (its widget's settings name it)
#   desktop.sh configured <server> <topics> all three are done
#   desktop.sh works                       one run of the viewer reached the server
# The viewer is copied to ~/.local/share/ntfy-menubar/, so the link outlives the plugin's version
# folder, and the copy is kept in step with the recipe's. An entry named ntfy.1m.sh that the
# person put in the app's folder is kept. Settings: ~/.config/ntfy-menubar/config, where only the
# server and topics lines are the recipe's; the access token stays in the keychain, in no file.
# Reference: plugin/docs/moving-parts/recipe-ntfy.md.

set -u
SRC="$(cd "${0%/*}" && pwd)/ntfy.1m.sh"
COPY="${XDG_DATA_HOME:-${HOME}/.local/share}/ntfy-menubar/ntfy.1m.sh"
CONF="${XDG_CONFIG_HOME:-${HOME}/.config}/ntfy-menubar/config"
APPLETS="${XDG_CONFIG_HOME:-${HOME}/.config}/plasma-org.kde.plasma.desktop-appletsrc"

# app_dir: the plugin folder of SwiftBar (from its settings) or Argos (which makes ~/.config/argos
# when it first starts); fails when neither is there.
app_dir() {
  local d
  if command -v defaults >/dev/null 2>&1 && d=$(defaults read com.ameba.SwiftBar PluginDirectory 2>/dev/null); then
    case ${d} in "~"*) d="${HOME}${d#\~}" ;; *) ;; esac
    if [[ -n ${d} ]] && [[ -d ${d} ]]; then
      printf '%s\n' "${d}"
      return 0
    fi
  fi
  [[ -d "${HOME}/.config/argos" ]] || return 1
  printf '%s\n' "${HOME}/.config/argos"
}

# kargos_installed: KDE's Kargos widget is installed, for this person or for everyone.
kargos_installed() {
  local d
  for d in "${XDG_DATA_HOME:-${HOME}/.local/share}" /usr/share; do
    [[ -d "${d}/plasma/plasmoids/org.kde.kargos" ]] && return 0
  done
  return 1
}

# kargos_set: the Kargos widget's settings name the copy.
kargos_set() { [[ -f ${APPLETS} ]] && grep -qF "${COPY}" "${APPLETS}"; }

# config_set <server> <topics>: the settings name this server and these topics.
config_set() {
  [[ -n $2 ]] && [[ -f ${CONF} ]] || return 1
  (
    NTFY_SERVER="" NTFY_TOPICS=""
    # shellcheck source=/dev/null # the viewer's settings
    . "${CONF}" >/dev/null 2>&1
    [[ ${NTFY_SERVER%/} == "$1" ]] && [[ ${NTFY_TOPICS} == "$2" ]]
  )
}

# write_config <server> <topics>: set the two lines, keeping the person's other settings.
write_config() {
  local tmp
  mkdir -p "${CONF%/*}" || return 1
  tmp=$(mktemp "${CONF}.XXXXXX") || return 1
  {
    [[ ! -f ${CONF} ]] || grep -v -E '^(NTFY_SERVER|NTFY_TOPICS)=' "${CONF}"
    printf 'NTFY_SERVER=%q\nNTFY_TOPICS=%q\n' "$1" "$2"
  } >"${tmp}" && mv "${tmp}" "${CONF}"
}

# entry: what the app runs: the entry in its folder, or the copy for Kargos.
entry() {
  local dir
  if dir=$(app_dir); then printf '%s\n' "${dir}/ntfy.1m.sh"; else printf '%s\n' "${COPY}"; fi
}

case "${1:-}" in
  app) app_dir >/dev/null || kargos_installed ;;
  folder) app_dir >/dev/null ;;
  install)
    mkdir -p "${COPY%/*}" || exit 1
    cmp -s "${SRC}" "${COPY}" || { cp "${SRC}" "${COPY}" && chmod +x "${COPY}"; } || exit 1
    write_config "$2" "$3" || exit 1
    if dir=$(app_dir); then
      if [[ -e "${dir}/ntfy.1m.sh" ]] || [[ -L "${dir}/ntfy.1m.sh" ]]; then
        [[ ${dir}/ntfy.1m.sh -ef ${COPY} ]] || echo "Kept the ntfy.1m.sh already in ${dir}."
      else
        ln -s "${COPY}" "${dir}/ntfy.1m.sh" || exit 1
        echo "The menu bar shows ntfy's messages now (plugin ${dir}/ntfy.1m.sh)."
      fi
    fi
    ;;
  linked)
    cmp -s "${SRC}" "${COPY}" && config_set "$2" "$3" || exit 1
    if dir=$(app_dir); then [[ -e "${dir}/ntfy.1m.sh" ]]; fi
    ;;
  kargos) kargos_set ;;
  configured)
    cmp -s "${SRC}" "${COPY}" && config_set "$2" "$3" || exit 1
    if dir=$(app_dir); then
      [[ -e "${dir}/ntfy.1m.sh" ]]
    else
      kargos_installed && kargos_set
    fi
    ;;
  works)
    # A state folder of its own, so the check notifies nothing and leaves the menu's read marks.
    state=$(mktemp -d) || exit 1
    plugin=$(entry) || exit 1
    out=$(XDG_STATE_HOME="${state}" "${plugin}" 2>/dev/null) || out=""
    rm -rf "${state}"
    [[ ${out%%$'\n'*} =~ ^🔔( [0-9]+)?$ ]]
    ;;
  *)
    echo "usage: desktop.sh app|folder|install|linked|kargos|configured|works [<server> <topics>]" >&2
    exit 2
    ;;
esac
