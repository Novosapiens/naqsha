# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154 # bats sets BATS_*; naqsha.bats reads NAQSHA_ROOT
# Shared by the tests: bats-support and bats-assert (found on BATS_LIB_PATH), and a bin folder of
# stand-ins put first on PATH.
bats_load_library bats-support
bats_load_library bats-assert

NAQSHA_ROOT=$(cd "${BATS_TEST_DIRNAME}/.." && pwd)

# naqsha_setup: a fresh bin folder for the test's stand-ins, first on PATH. With NAQSHA_TEST_BASH
# set (such as macOS's own /bin/bash, 3.2), that bash is the one on PATH, so it runs the program.
naqsha_setup() {
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  [[ -z ${NAQSHA_TEST_BASH:-} ]] || ln -s "${NAQSHA_TEST_BASH}" "${BATS_TEST_TMPDIR}/bin/bash"
  export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
}

# stand_in <name> <script>: a command of that name on PATH, running the script.
stand_in() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" >"${BATS_TEST_TMPDIR}/bin/$1"
  chmod +x "${BATS_TEST_TMPDIR}/bin/$1"
}
