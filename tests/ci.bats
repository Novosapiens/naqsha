#!/usr/bin/env bats
# tests/ci: runs this repo's CI on a commit in the pod the clone's git config names, never falling
# back to this machine once one is named, and here when none is.
# Each test has a clone of its own, whose tests/local-ci only says that it ran here. A stand-in
# kubectl plays the pod: FAKE_PHASE is the pod's phase, FAKE_SAID what the run prints; it keeps the
# files it was sent, and each commit it was asked to run.
load helpers
bats_require_minimum_version 1.5.0

setup() {
  naqsha_setup
  export HOME="${BATS_TEST_TMPDIR}" FAKE="${BATS_TEST_TMPDIR}/pod" FAKE_PHASE=Running FAKE_SAID='ci: the run ended with 0'
  unset NAQSHA_CI_LOCAL KUBECONFIG
  mkdir -p "${FAKE}"
  : >"${FAKE}/runs"
  CLONE="${BATS_TEST_TMPDIR}/clone"
  mkdir -p "${CLONE}/tests"
  cp "${NAQSHA_ROOT}/tests/ci" "${CLONE}/tests/ci"
  printf '#!/usr/bin/env bash\necho "ran here"\n' >"${CLONE}/tests/local-ci"
  chmod +x "${CLONE}/tests/local-ci"
  git -C "${CLONE}" init -q
  git -C "${CLONE}" config user.name t
  git -C "${CLONE}" config user.email t@t
  git -C "${CLONE}" add -A
  git -C "${CLONE}" commit -qm first
  # shellcheck disable=SC2016 # the $ are for the stand-in's bash
  stand_in kubectl 'case $1 in
  get) [[ -n ${FAKE_PHASE} ]] || exit 1; printf %s "${FAKE_PHASE}" ;;
  exec) tar -tf - >"${FAKE}/files"; echo "$3 ${KUBECONFIG:-none}" >>"${FAKE}/runs"; echo "${FAKE_SAID}" ;;
esac'
}

# pod: the clone names a pod.
pod() {
  git -C "${CLONE}" config naqsha.ciPod box
  git -C "${CLONE}" config naqsha.ciKubeconfig "${HOME}/kube"
}

# bats test_tags=issue:118
@test "with a pod named, the commit's files go to it, and a run that passes there passes" {
  pod
  echo changed >"${CLONE}/not-committed"
  run "${CLONE}/tests/ci"
  assert_success
  refute_output --partial 'ran here'
  run cat "${FAKE}/runs" "${FAKE}/files"
  assert_output "box ${HOME}/kube
tests/
tests/ci
tests/local-ci"
}

# bats test_tags=issue:118
@test "a run that fails in the pod fails" {
  pod
  FAKE_SAID='ci: the run ended with 1' run "${CLONE}/tests/ci"
  assert_failure 1
  refute_output --partial 'ran here'
}

# bats test_tags=issue:118
@test "a run cut short, or a pod that isn't there, fails and says why, and nothing runs here" {
  pod
  FAKE_SAID='ok 12 a test' run "${CLONE}/tests/ci"
  assert_failure 2
  assert_output --partial "the run in the pod box didn't finish"
  refute_output --partial 'ran here'
  FAKE_PHASE=Pending run "${CLONE}/tests/ci"
  assert_failure 2
  assert_output --partial "the pod box isn't running (Pending), so nothing was tested"
  FAKE_PHASE='' run "${CLONE}/tests/ci"
  assert_failure 2
  assert_output --partial "the pod box isn't running (can't be reached), so nothing was tested"
  refute_output --partial 'ran here'
}

# bats test_tags=issue:118
@test "with no pod named, or NAQSHA_CI_LOCAL=1, it runs here" {
  run "${CLONE}/tests/ci"
  assert_success
  assert_output 'ran here'
  pod
  NAQSHA_CI_LOCAL=1 run "${CLONE}/tests/ci"
  assert_success
  assert_output 'ran here'
  run cat "${FAKE}/runs"
  assert_output ''
}

# bats test_tags=issue:118
@test "the hook --install writes tests each commit pushed once, stops a push whose run fails, and passes a deletion" {
  local remote="${BATS_TEST_TMPDIR}/remote.git"
  pod
  git init -q --bare "${remote}"
  git -C "${CLONE}" remote add origin "${remote}"
  run "${CLONE}/tests/ci" --install
  assert_success
  git -C "${CLONE}" branch same
  git -C "${CLONE}" -c user.name=t commit -q --allow-empty -m second
  git -C "${CLONE}" branch other
  run git -C "${CLONE}" push -q origin HEAD:refs/heads/a other same
  assert_success
  run grep -c . "${FAKE}/runs"
  assert_output 2
  run git -C "${CLONE}" push -q origin :refs/heads/a
  assert_success
  run grep -c . "${FAKE}/runs"
  assert_output 2
  git -C "${CLONE}" commit -q --allow-empty -m third
  FAKE_SAID='ci: the run ended with 1' run git -C "${CLONE}" push -q origin HEAD:refs/heads/b
  assert_failure
  run git -C "${remote}" rev-parse -q --verify refs/heads/b
  assert_failure
}
