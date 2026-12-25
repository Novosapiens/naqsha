# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154 # bats sets BATS_*; naqsha.bats reads NAQSHA_ROOT
# Shared by the tests: bats-support and bats-assert (found on BATS_LIB_PATH), and a bin folder of
# stand-ins put first on PATH.
bats_load_library bats-support
bats_load_library bats-assert

NAQSHA_ROOT=$(cd "${BATS_TEST_DIRNAME}/.." && pwd)

# naqsha_setup: a fresh bin folder for the test's stand-ins, first on PATH, and no git variables.
# With NAQSHA_TEST_BASH set (such as macOS's own /bin/bash, 3.2), that bash is the one on PATH, so
# it runs the program. With NAQSHA_TEST_JQ set, that jq is the one on PATH.
naqsha_setup() {
  # Under a git hook GIT_DIR and others are set: the tests' git -C <dir> must not use them.
  local git_vars var
  git_vars=$(git rev-parse --local-env-vars)
  while IFS= read -r var; do unset "${var}"; done <<<"${git_vars}"
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  [[ -z ${NAQSHA_TEST_BASH:-} ]] || ln -s "${NAQSHA_TEST_BASH}" "${BATS_TEST_TMPDIR}/bin/bash"
  [[ -z ${NAQSHA_TEST_JQ:-} ]] || ln -s "${NAQSHA_TEST_JQ}" "${BATS_TEST_TMPDIR}/bin/jq"
  export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
}

# stand_in <name> <script>: a command of that name on PATH, running the script.
stand_in() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"${BATS_TEST_TMPDIR}/bin/$1"
  chmod +x "${BATS_TEST_TMPDIR}/bin/$1"
}

# alone_tools <dir>: links in <dir> to only the tools the program names (bash, jq, yq, jsonschema,
# git, curl) and the system's basic ones, for a PATH with nothing else on it. jsonschema from npm
# is a node script: its interpreter comes with it.
alone_tools() {
  local t at line=""
  mkdir -p "$1"
  for t in bash jq yq jsonschema git curl dirname mktemp cat sed grep rm uname; do
    at=$(command -v "${t}") || fail "no ${t} for the test"
    ln -s "${at}" "$1/${t}"
  done
  read -r line <"$1/jsonschema" || true
  if [[ ${line} == '#!'*node* ]]; then
    at=$(command -v node) || fail "no node for the test (jsonschema is a node script)"
    ln -s "${at}" "$1/node"
  fi
}
