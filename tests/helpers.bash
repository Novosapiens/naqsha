# shellcheck shell=bash
# Shared by the tests: bats-support and bats-assert (found on BATS_LIB_PATH), and a bin folder of
# stand-ins put first on PATH.
bats_load_library bats-support
bats_load_library bats-assert

NAQSHA_ROOT=$(cd "${BATS_TEST_DIRNAME}/.." && pwd)

# naqsha_setup: a fresh bin folder for the test's stand-ins, first on PATH.
naqsha_setup() {
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
}
