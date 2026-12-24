#!/usr/bin/env bats
# Naqsha in Woodpecker itself: each test runs a workflow with woodpecker-cli exec on the local
# backend, where a plugin step's image is a program on PATH, so image: naqsha is this repo's
# bin/naqsha. Woodpecker compiles the workflow, hands the ready step its settings as it does in
# production (PLUGIN_<NAME>, from_secret resolved), and starts no step after a failed one.
# Skipped where there's no woodpecker-cli; tests/local-ci builds one.
load helpers

setup() {
  command -v woodpecker-cli >/dev/null 2>&1 || skip "no woodpecker-cli on PATH (tests/local-ci builds one)"
  naqsha_setup
  export PATH="${NAQSHA_ROOT}/bin:${PATH}"
  WS="${BATS_TEST_TMPDIR}/ws"
  mkdir -p "${WS}/.woodpecker"
  git -C "${WS}" init -q
  git -C "${WS}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m first
  printf 'build --jobs=4\n' >"${WS}/.bazelrc"
}

# woodpecker <yaml> [<secrets yaml>]: the workflow, run by woodpecker-cli exec in the checkout, with
# those secrets in Woodpecker's store (a file: --secrets keeps quotes as part of a value).
woodpecker() {
  printf '%s\n' "$1" >"${WS}/.woodpecker/w.yml"
  printf '%s\n' "${2:-{\}}" >"${BATS_TEST_TMPDIR}/secrets.yml"
  cd "${WS}" || return 1
  run woodpecker-cli exec --backend-engine local --secrets-file "${BATS_TEST_TMPDIR}/secrets.yml" .woodpecker/w.yml
}

@test "Woodpecker runs the ready step as a plugin, and the steps after it when every need is there" {
  # $${...}: Woodpecker substitutes ${...} in the file itself, without the secrets; $$ leaves it to
  # the step's shell.
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      configs: {bazel: .bazelrc}
      files: [.bazelrc]
      history: full
      uses: {runners: 2, cache: 1-5}
      secrets: &secrets
        GH_TOKEN: {from_secret: gh_token}
  - name: after
    image: bash
    environment: *secrets
    commands: ['"'"'echo "after ran, its token $${#GH_TOKEN} long"'"'"']' 'gh_token: abc'
  assert_success
  assert_output --partial 'ready: secret GH_TOKEN: set'
  assert_output --partial 'ready: config bazel: .bazelrc is in the checkout'
  assert_output --partial 'ready: w has all it needs'
  assert_output --partial 'after ran, its token 3 long'
  refute_output --partial abc
}

@test "Woodpecker starts no step after a ready step that finds a need missing" {
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings: {configs: {shellcheck: .shellcheckrc}}
  - name: after
    image: bash
    commands: [echo "after ran"]'
  assert_failure
  assert_output --partial 'ready: MISSING config shellcheck: the checkout has no .shellcheckrc'
  refute_output --partial 'after ran'
}

@test "Woodpecker hands the plugin a secret that is set but empty, and ready fails on it" {
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      secrets: {GH_TOKEN: {from_secret: gh_token}}
  - name: after
    image: bash
    commands: [echo "after ran"]' 'gh_token: ""'
  assert_failure
  assert_output --partial 'ready: MISSING secret GH_TOKEN: it is empty'
  refute_output --partial 'after ran'
}

@test "Woodpecker itself refuses a secret it doesn't have, before ready runs" {
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      secrets: {GH_TOKEN: {from_secret: gh_token}}
  - name: after
    image: bash
    commands: [echo "after ran"]'
  assert_failure
  assert_output --partial 'secret "gh_token" not found'
  refute_output --partial 'ready:'
}

@test "Woodpecker joins a top-level list with commas, so an item with one reaches the plugin as two (lint catches it)" {
  : >"${WS}/a,b.txt"
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      files: ["a,b.txt"]
      configs: {tool: "a,b.txt"}
  - name: after
    image: bash
    commands: [echo "after ran"]'
  assert_failure
  assert_output --partial 'ready: config tool: a,b.txt is in the checkout'
  assert_output --partial 'ready: MISSING file a: '
  assert_output --partial 'ready: MISSING file b.txt: '
}

@test "Woodpecker's steps after ready read the settings it hands them, from the workspace they share" {
  printf '{"ci": {"engine": "woodpecker"}}\n' >"${WS}/config.json"
  printf '%s\n' '{"properties": {"ci": {"$ref": "#/$defs/ci"}}, "$defs": {"ci": {"properties": {"runners": {"default": 2}}}}}' \
    >"${WS}/config.schema.json"
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      settings: {file: config.json, schema: config.schema.json, keys: [ci.engine, ci.runners]}
  - name: after
    image: bash
    commands: [jq -c . .naqsha/settings.json]'
  assert_success
  assert_output --partial 'ready: setting ci.runners: the default config.schema.json gives'
  assert_output --partial '{"ci.engine":"woodpecker","ci.runners":2}'
}

@test "Woodpecker starts no step after a ready step that finds a setting with no value" {
  printf '{"ci": {}}\n' >"${WS}/config.json"
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      settings: {file: config.json, keys: [ci.engine]}
  - name: after
    image: bash
    commands: [echo "after ran"]'
  assert_failure
  assert_output --partial 'ready: MISSING setting ci.engine'
  refute_output --partial 'after ran'
  assert [ ! -e "${WS}/.naqsha/settings.json" ]
}

# bats test_tags=issue:37
@test "Woodpecker's steps after ready read the checks and the stage it hands them, and naqsha ran fails the step that ran a check the map doesn't have" {
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      stage: [pull-request, merge-queue]
      checks:
        sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed}
        md: {does: Checks Markdown., step: lint, tool: markdownlint, files: changed}
  - name: lint
    image: bash
    commands:
      - jq -c "[.stage, (.checks | keys)]" .naqsha/settings.json
      - printf "ran\tsh\nskipped\tmd\tno Markdown file changed\n" >.naqsha/ran.tsv
      - naqsha ran .naqsha/ran.tsv --step lint
      - printf "ran\tspell\n" >>.naqsha/ran.tsv
      - naqsha ran .naqsha/ran.tsv --step lint
  - name: after
    image: bash
    commands: [echo "after ran"]'
  assert_failure
  assert_output --partial 'ready: checks: md, sh, in .naqsha/settings.json for the steps after ready'
  assert_output --partial '[["pull-request","merge-queue"],["md","sh"]]'
  assert_output --partial "naqsha ran: what ran is what the map says: 1 ran, 1 skipped (.naqsha/ran.tsv against step lint's checks in .naqsha/settings.json)"
  assert_output --partial "naqsha ran: spell ran and isn't on the map: add it to the ready step's checks, or stop running it"
  refute_output --partial 'after ran'
}

# bats test_tags=issue:85
@test "Woodpecker's step after ready checks only the files its check's list holds, the changed ones still in the checkout" {
  printf 'echo a\n' >"${WS}/a.sh"
  printf 'echo b\n' >"${WS}/b.sh"
  git -C "${WS}" add a.sh b.sh
  git -C "${WS}" -c user.name=t -c user.email=t@t commit -q -m scripts
  printf '%s\n' 'steps:
  - name: ready
    image: naqsha
    settings:
      checks:
        sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed}
  - name: lint
    image: bash
    commands:
      - jq -r ".checks.sh.list // empty | .[] | \"lint gets \(.)\"" .naqsha/settings.json' >"${WS}/.woodpecker/w.yml"
  printf '{}\n' >"${BATS_TEST_TMPDIR}/secrets.yml"
  cd "${WS}" || return 1
  run woodpecker-cli exec --backend-engine local --secrets-file "${BATS_TEST_TMPDIR}/secrets.yml" \
    --pipeline-changed-files '["a.sh","gone.sh"]' .woodpecker/w.yml
  assert_success
  assert_output --partial 'ready: check sh gets 1 of the changed files that are in the checkout (list)'
  assert_output --partial 'lint gets a.sh'
  refute_output --partial 'lint gets b.sh'
  refute_output --partial 'lint gets gone.sh'
}

@test "Woodpecker hands the plugin does and why, which it takes as the map's, and runs the steps after it" {
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Prints that the step after ready ran.
      configs: {bazel: .bazelrc}
      files: [.bazelrc]
      why:
        configs: {bazel: "Bazel reads its options from it, with a comma, and a colon: here."}
        files: {.bazelrc: the step after ready reads it.}
  - name: after
    image: bash
    commands: [echo "after ran"]'
  assert_success
  assert_output --partial 'ready: w has all it needs'
  assert_output --partial 'after ran'
}

@test "Woodpecker runs a trigger: ci-changes workflow whose when paths --write set, when it can't tell what changed" {
  printf '%s\n' 'when: [{event: manual}]
steps:
  - name: ready
    image: naqsha
    settings:
      does: Prints that the step after ready ran.
      leaves: []
      trigger: ci-changes
      configs: {bazel: .bazelrc}
      why: {configs: {bazel: the step after ready reads it.}}
  - name: after
    image: bash
    commands: [echo "after ran"]' >"${WS}/.woodpecker/w.yml"
  run naqsha paths "${WS}/.woodpecker" --write
  assert_success
  run naqsha lint "${WS}/.woodpecker"
  assert_success
  cd "${WS}" || return 1
  printf '{}\n' >"${BATS_TEST_TMPDIR}/secrets.yml"
  run woodpecker-cli exec --backend-engine local --secrets-file "${BATS_TEST_TMPDIR}/secrets.yml" .woodpecker/w.yml
  assert_success
  assert_output --partial 'ready: w has all it needs'
  assert_output --partial 'after ran'
}

@test "Woodpecker runs a ready step in a workflow with no clone, checking what needs none" {
  woodpecker 'skip_clone: true
steps:
  - name: ready
    image: naqsha
    settings:
      does: Passes once the others passed.
      secrets: &secrets
        GH_TOKEN: {from_secret: gh_token}
      machine: [awake]
  - name: gate
    image: bash
    environment: *secrets
    commands: [echo "gate ran"]' 'gh_token: abc'
  assert_success
  assert_output --partial 'ready: secret GH_TOKEN: set'
  assert_output --partial 'ready: w has all it needs'
  assert_output --partial 'gate ran'
}

@test "Woodpecker's steps after ready read their time limit from the file ready hands them" {
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs a step within its limit.
      leaves: []
      limits: {time: {after: 2m}}
      why: {limits: {time: the step must not hang the runner.}}
  - name: after
    image: bash
    commands: ['"'"'echo "after may run $(jq -r .limits.time.after .naqsha/settings.json)s"'"'"']'
  assert_success
  assert_output --partial 'ready: limits: after 120s'
  assert_output --partial 'after may run 120s'
}

@test "Woodpecker's build step reads the builder ready picked from the file ready hands it" {
  # Issue: #25
  stand_in podman 'exit 125'
  stand_in docker '[[ $1 == info ]]'
  printf 'FROM scratch\n' >"${WS}/Dockerfile"
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the steps image.
      leaves: []
      makes: {images: {steps: {build: Dockerfile, builder: [native]}}}
  - name: build
    image: bash
    commands: ['"'"'echo "build with $(jq -r .builders.steps.program .naqsha/settings.json)"'"'"']'
  assert_success
  assert_output --partial 'ready: builder steps: native (docker)'
  assert_output --partial 'build with docker'
}

@test "Woodpecker starts no build step when no tool on the builder list works" {
  # Issue: #25
  stand_in podman 'exit 125'
  stand_in docker 'exit 1'
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the steps image.
      leaves: []
      makes: {images: {steps: {build: Dockerfile, builder: [native]}}}
  - name: build
    image: bash
    commands: [echo "build ran"]'
  assert_failure
  assert_output --partial "ready: MISSING builder steps: none of native works here"
  refute_output --partial 'build ran'
}

@test "Woodpecker runs a step that doesn't wait for ready even when ready fails, once a step has depends_on" {
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings: {files: [gone.txt]}
  - name: gated
    image: bash
    depends_on: [ready]
    commands: [echo "gated ran"]
  - name: chained
    image: bash
    depends_on: [gated]
    commands: [echo "chained ran"]
  - name: loose
    image: bash
    commands: [echo "loose ran"]'
  assert_failure
  assert_output --partial 'ready: MISSING file gone.txt'
  assert_output --partial 'loose ran'
  refute_output --partial 'gated ran'
  refute_output --partial 'chained ran'
}

# bats test_tags=issue:49
@test "Woodpecker hands the plugin a service named by its secret whole, and ready asks its address without printing it" {
  # A list with a map in it reaches the plugin as JSON. Nothing listens on port 9, so the address
  # doesn't answer.
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      services: [{secret: HOOK}]
      secrets: {HOOK: {from_secret: hook}}
  - name: after
    image: bash
    commands: [echo "after ran"]' 'hook: http://127.0.0.1:9/s3cr3t-path'
  assert_failure
  assert_output --partial "ready: MISSING service secret:HOOK: the address in HOOK doesn't answer (HTTP 000)"
  refute_output --partial s3cr3t
  refute_output --partial 'after ran'
}

@test "Woodpecker's step with a condition of its own reads its skips answer and passes without its work" {
  # Issue: #84
  cat >"${WS}/ext-steps" <<'X'
#!/usr/bin/env bash
case $1 in
  names) echo '{"only": {"has-conflicts": "the change has a merge conflict", "tests-ran": "a test ran"}}' ;;
  only) case $2 in has-conflicts) echo "the change has no conflict"; exit 1 ;; *) echo "the tests ran"; exit 0 ;; esac ;;
  schema) echo '{}' ;;
  *) exit 0 ;;
esac
X
  chmod +x "${WS}/ext-steps"
  woodpecker 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Fixes merge conflicts and builds the test report.
      leaves: []
      extension: ./ext-steps
      only: {conflicts: has-conflicts, report: tests-ran}
      why:
        only:
          conflicts: A change with no conflict has nothing to fix.
          report: With no test run there is nothing to report.
  - name: conflicts
    image: bash
    commands:
      - '"'"'if [ "$(jq -r ".skips.conflicts // false" .naqsha/settings.json)" = true ]; then echo "conflicts skipped"; exit 0; fi'"'"'
      - echo "conflicts fixed"
  - name: report
    image: bash
    commands:
      - '"'"'if [ "$(jq -r ".skips.report // false" .naqsha/settings.json)" = true ]; then echo "report skipped"; exit 0; fi'"'"'
      - echo "report built"'
  assert_success
  assert_output --partial 'ready: step conflicts skips its work: skips.conflicts is true, so it passes without it'
  # The step's own lines, not the command Woodpecker echoes before it.
  assert_line --regexp '^\[conflicts:L[0-9]+:[0-9]+s\] conflicts skipped$'
  refute_line --regexp '^\[conflicts:L[0-9]+:[0-9]+s\] conflicts fixed$'
  assert_line --regexp '^\[report:L[0-9]+:[0-9]+s\] report built$'
  refute_line --regexp '^\[report:L[0-9]+:[0-9]+s\] report skipped$'
}
