#!/usr/bin/env bats
# Naqsha: a workflow's ready step is a Woodpecker plugin whose settings say what the steps after it
# need. As the plugin it checks each need in the checkout and fails, naming each missing one, so
# Woodpecker starts no step after it; a hint is only noted; kinds it doesn't know go to the
# extension its settings name. explain prints the map, with what each workflow does and why each
# need is there; lint holds .woodpecker/ to the schema, and each need to a reason.
# Each plugin test plays Woodpecker: the settings, handed to the program as Woodpecker hands them
# (PLUGIN_<NAME>: a list joined with commas, a map as JSON), in a checkout of its own (CI_WORKSPACE).
# Stand-ins: curl (fake-curl) for the services; an extension script that knows one kind, widgets,
# and one builder, dagger (down when FAKE_DAGGER=down); podman and docker where a test needs them.
load helpers
bats_require_minimum_version 1.5.0

setup() {
  naqsha_setup
  # NAQSHA: the program under test, a release's one file when CI sets it; else the repo's.
  NQ="${NAQSHA:-${NAQSHA_ROOT}/bin/naqsha}"
  ln -s "${BATS_TEST_DIRNAME}/fake-curl" "${BATS_TEST_TMPDIR}/bin/curl"
  export FAKE_CURL_RULES="${BATS_TEST_TMPDIR}/curl-rules" FAKE_CURL_LOG="${BATS_TEST_TMPDIR}/curl-log"
  : >"${FAKE_CURL_RULES}"
  : >"${BATS_TEST_TMPDIR}/empty"
  WS="${BATS_TEST_TMPDIR}/ws"
  mkdir -p "${WS}"
  git -C "${WS}" init -q
  git -C "${WS}" -c user.name=t -c user.email=t@t commit -q --allow-empty -m first
  printf 'build --jobs=4\n' >"${WS}/.bazelrc"
  export CI_WORKSPACE="${WS}" CI_WORKFLOW_NAME=test
  # A test that plays a change with files sets Woodpecker's list itself.
  unset CI_PIPELINE_FILES
  # The extension: widgets, a kind of its own; a widget named gone is missing. It says which
  # secrets it was handed, by name.
  cat >"${WS}/ext" <<'EOF'
#!/usr/bin/env bash
case $1 in
  schema) echo '{"properties": {"widgets": {"type": "array", "items": {"type": "string"}}}}' ;;
  check)
    in=$(cat)
    [[ -z ${GH_TOKEN:-} ]] || echo "ext: handed GH_TOKEN"
    rc=0
    for w in $(jq -r '.needs.widgets // [] | .[]' <<<"$in"); do
      if [[ $w == gone ]]; then echo "ready: MISSING widget:$w: it is gone"; rc=1; else echo "ready: widget:$w: ok"; fi
    done
    for w in $(jq -r '.hints.widgets // [] | .[]' <<<"$in"); do echo "ready: note: widget:$w: a hint"; done
    exit "$rc" ;;
  explain) jq -r '.needs.widgets // [] | .[] | "widget \(.)"' ;;
  builder)
    if [[ $2 == dagger && ${FAKE_DAGGER:-up} == up ]]; then echo "a Dagger engine answers"; exit 0; fi
    echo "no Dagger engine answers"; exit 1 ;;
  *) exit 2 ;;
esac
EOF
  chmod +x "${WS}/ext"
}

# answers <url glob> <status>: what fake curl answers for a URL.
answers() { printf '%s\t%s\t%s\n' "$1" "$2" "${BATS_TEST_TMPDIR}/empty" >>"${FAKE_CURL_RULES}"; }

# plugin <settings JSON>: runs the program as Woodpecker runs a plugin step with those settings:
# each top key a PLUGIN_<KEY> variable, a list of plain values joined with commas, a map as JSON.
plugin() {
  local name value
  while IFS=$'\t' read -r name value; do
    export "${name}=${value}"
  done < <(jq -r 'to_entries[] | "PLUGIN_\(.key | ascii_upcase)\t\(.value
    | if type == "array" and all(.[]; type != "object" and type != "array") then map(tostring) | join(",")
      elif type == "object" or type == "array" then tojson else tostring end)"' <<<"$1")
  run "${NQ}"
}

# workflow <name> <yaml>: a workflow file in the checkout's .woodpecker.
workflow() {
  mkdir -p "${WS}/.woodpecker"
  printf '%s\n' "$2" >"${WS}/.woodpecker/$1.yml"
}

@test "a ready step whose needs are all there passes, each need said, and no secret's value printed" {
  answers 'https://status.example.test/*' 200
  plugin '{"configs": {"bazel": ".bazelrc"}, "files": [".bazelrc"], "history": "full",
    "services": ["https://status.example.test/health"], "secrets": {"GH_TOKEN": "gh-secret-value"}}'
  assert_success
  assert_line 'ready: secret GH_TOKEN: set'
  assert_line 'ready: config bazel: .bazelrc is in the checkout'
  assert_line 'ready: file .bazelrc: in the checkout'
  assert_line 'ready: history full: the clone has it'
  assert_line 'ready: service https://status.example.test/health: it answers'
  assert_line 'ready: test has all it needs'
  refute_output --partial gh-secret-value
}

@test "a ready step missing a config file, a secret and a service fails, naming each one" {
  plugin '{"configs": {"bazel": ".bazelrc", "shellcheck": ".shellcheckrc"},
    "services": ["https://down.example.test"], "secrets": {"GH_TOKEN": "", "BB_KEY": "bb"}}'
  assert_failure 1
  assert_line --regexp '^ready: MISSING config shellcheck: the checkout has no \.shellcheckrc.*To fix it: '
  assert_line --regexp '^ready: MISSING secret GH_TOKEN: it is empty\. To fix it: '
  assert_line --regexp '^ready: MISSING service https://down\.example\.test: it doesn.t answer \(HTTP 000\)'
  assert_line "ready: test doesn't run: 3 of its needs missing: secret GH_TOKEN; config shellcheck; service https://down.example.test"
}

@test "a need under hints that is missing is only noted, and the step goes on" {
  plugin '{"configs": {"bazel": ".bazelrc"}, "hints": {"services": ["https://down.example.test"], "files": ["gone.txt"]}}'
  assert_success
  assert_line --regexp '^ready: note: service https://down\.example\.test: .*the steps run without it$'
  assert_line --regexp '^ready: note: file gone\.txt: .*the steps run without it$'
  assert_line 'ready: test has all it needs'
}

@test "a secret holding Woodpecker's placeholder fails the check" {
  plugin '{"placeholder": "not-kept", "secrets": {"GH_TOKEN": "not-kept"}}'
  assert_failure 1
  assert_line --regexp '^ready: MISSING secret GH_TOKEN: it holds only the placeholder \(not-kept\)'
}

@test "settings hands the steps each key's value, the config file's or its schema's default, as one file" {
  printf '%s' '{"ci": {"engine": "ssh://box", "fast": false}}' >"${WS}/config.json"
  printf '%s' '{"properties": {"ci": {"$ref": "#/$defs/ci"}}, "$defs": {"ci": {"properties": {"jobs": {"default": 4}}}}}' >"${WS}/schema.json"
  plugin '{"settings": {"file": "config.json", "schema": "schema.json", "keys": ["ci.engine", "ci.fast", "ci.jobs"]}}'
  assert_success
  assert_line 'ready: setting ci.engine: from config.json'
  assert_line 'ready: setting ci.jobs: the default schema.json gives'
  run jq -c . "${WS}/.naqsha/settings.json"
  assert_output '{"ci.engine":"ssh://box","ci.fast":false,"ci.jobs":4}'
}

@test "settings reads a schema longer than one command-line argument may be, and still takes its defaults" {
  printf '%s' '{"ci": {"engine": "ssh://box"}}' >"${WS}/config.json"
  # Linux refuses an argument of 131,072 bytes or more.
  jq -nc '{properties: {ci: {properties: {engine: {description: ("x" * 200000)}, jobs: {default: 4}}}}}' >"${WS}/schema.json"
  plugin '{"settings": {"file": "config.json", "schema": "schema.json", "keys": ["ci.engine", "ci.jobs"]}}'
  assert_success
  assert_line 'ready: setting ci.engine: from config.json'
  assert_line 'ready: setting ci.jobs: the default schema.json gives'
  run jq -c . "${WS}/.naqsha/settings.json"
  assert_output '{"ci.engine":"ssh://box","ci.jobs":4}'
}

@test "settings writes to the file its to names" {
  printf '%s' '{"repo": "o/r"}' >"${WS}/config.json"
  plugin '{"settings": {"file": "config.json", "keys": ["repo"], "to": "out/run.json"}}'
  assert_success
  run jq -r '.repo' "${WS}/out/run.json"
  assert_output 'o/r'
}

@test "a setting with no value and no default fails the ready step, naming it, and nothing is written" {
  printf '%s' '{"ci": {}}' >"${WS}/config.json"
  printf '%s' '{"properties": {"ci": {"properties": {"jobs": {"type": "integer"}}}}}' >"${WS}/schema.json"
  plugin '{"settings": {"file": "config.json", "schema": "schema.json", "keys": ["ci.jobs"]}}'
  assert_failure 1
  assert_line --regexp '^ready: MISSING setting ci\.jobs: config\.json has no ci\.jobs, and schema\.json gives no default\. To fix it: Set ci\.jobs in config\.json\.$'
  assert [ ! -e "${WS}/.naqsha/settings.json" ]
}

@test "settings with no config file, or a to outside the workspace, fails the ready step" {
  plugin '{"settings": {"file": "gone.json", "keys": ["repo"]}}'
  assert_failure 1
  assert_line --regexp '^ready: MISSING settings gone\.json: the checkout has no gone\.json'
  printf '%s' '{"repo": "o/r"}' >"${WS}/config.json"
  plugin '{"settings": {"file": "config.json", "keys": ["repo"], "to": "../out.json"}}'
  assert_failure 1
  assert_line --regexp '^ready: MISSING settings file \.\./out\.json: it isn.t a path inside the workspace'
  assert [ ! -e "${BATS_TEST_TMPDIR}/out.json" ]
}

@test "a setting the schema doesn't know is refused, named, before anything is checked" {
  plugin '{"configs": {"bazel": ".bazelrc"}, "gadgets": ["x"]}'
  assert_failure 2
  assert_output --partial "settings the schema doesn't know: gadgets"
  refute_output --partial 'ready: config bazel'
}

@test "the extension checks its own kinds, with the secrets in its environment, and a missing one fails the same way" {
  plugin '{"extension": "./ext", "widgets": ["here", "gone"], "hints": {"widgets": ["maybe"]}, "secrets": {"GH_TOKEN": "gh-secret-value"}}'
  assert_failure 1
  assert_line 'ext: handed GH_TOKEN'
  assert_line 'ready: widget:here: ok'
  assert_line 'ready: MISSING widget:gone: it is gone'
  assert_line 'ready: note: widget:maybe: a hint'
  assert_line --partial "ready: test doesn't run: 1 of its needs missing: the extension's needs"
}

@test "a kind only an extension knows, with no extension set, is refused" {
  plugin '{"widgets": ["here"]}'
  assert_failure 2
  assert_output --partial "settings the schema doesn't know: widgets"
}

@test "machine: the system the step runs on is checked, and a wrong one fails, naming it" {
  stand_in uname 'echo Darwin'
  plugin '{"machine": ["darwin"]}'
  assert_success
  assert_line 'ready: machine darwin: it is Darwin'
  plugin '{"machine": ["linux"]}'
  assert_failure 1
  assert_line --regexp '^ready: MISSING machine linux: this machine is Darwin\. To fix it: '
}

@test "machine awake: a way to keep the machine awake passes" {
  stand_in caffeinate 'exit 0'
  plugin '{"machine": ["awake"]}'
  assert_success
  assert_line 'ready: machine awake: it can be kept awake'
}

@test "a comma in a path inside a map reaches the plugin whole: Woodpecker hands a map over as JSON" {
  printf 'x\n' >"${WS}/a,b.conf"
  plugin '{"configs": {"tool": "a,b.conf"}}'
  assert_success
  assert_line 'ready: config tool: a,b.conf is in the checkout'
}

@test "lint fails on a top-level list item with a comma, which Woodpecker would hand over as two" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      files: ["a,b.txt", ok.txt]
      configs: {tool: "c,d.conf"}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --regexp "^test\.yml: the ready step's files has an item with a comma \(a,b\.txt\): Woodpecker joins"
  refute_output --partial 'c,d.conf'
}

@test "explain lists every workflow's steps with their needs, each config a link to its file" {
  workflow test 'labels: {lane: ci}
steps:
  - name: ready
    image: naqsha
    settings:
      configs: {bazel: [.bazelrc, .github/ci.bazelrc]}
      files: [.mergify.yml]
      history: full
      secrets: &secrets
        GH_TOKEN: {from_secret: gh_token}
      settings: {file: config.json, schema: schema.json, keys: [ci.engine, repo]}
      extension: ./ext
      widgets: [here]
      hints: {services: [https://status.example.test]}
  - name: test
    image: bash
    environment: *secrets
    commands: [make test]'
  workflow gate 'skip_clone: true
steps:
  - name: passed
    image: bash
    commands: [echo ok]'
  run "${NQ}" explain "${WS}/.woodpecker" --base https://example.test/r/
  assert_success
  assert_line 'test (.woodpecker/test.yml):'
  assert_line '  steps: ready, test'
  assert_line "  step test: secret GH_TOKEN, Woodpecker's gh_token"
  assert_line '  needs, checked by ready before test:'
  assert_line "    secret GH_TOKEN, Woodpecker's gh_token"
  assert_line '    config bazel: [.bazelrc](https://example.test/r/.bazelrc)'
  assert_line '    config bazel: [.github/ci.bazelrc](https://example.test/r/.github/ci.bazelrc)'
  assert_line '    file .mergify.yml: [.mergify.yml](https://example.test/r/.mergify.yml)'
  assert_line '    settings from [config.json](https://example.test/r/config.json), defaults from [schema.json](https://example.test/r/schema.json), as .naqsha/settings.json: ci.engine, repo'
  assert_line '    service https://status.example.test (the steps run without it)'
  assert_line '    widget here'
  assert_line 'gate (.woodpecker/gate.yml):'
  assert_line '  lists no needs: it has no ready step'
}

@test "explain links a config to its path in the repo when there's no GitHub remote to link to" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings: {configs: {bazel: .bazelrc}}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '    config bazel: [.bazelrc](.bazelrc)'
}

@test "lint passes workflows that start with a ready step whose settings the schema and the extension's allow" {
  workflow test 'steps:
  - name: ready
    image: example.test/tools/naqsha:1
    settings:
      does: Runs the tests.
      leaves: []
      configs: {bazel: .bazelrc}
      uses: {runners: 2, cache: 1-5}
      settings: {file: config.json, keys: [ci.engine]}
      extension: ./ext
      widgets: [here]
      why:
        configs: {bazel: Bazel builds the tests.}
        uses: {runners: two runners at once, cache: room for the downloads}
        settings: the tests read the engine to call
        widgets: {here: the tests start the widget}
  - name: test
    image: bash
    commands: [make test]'
  workflow gate 'skip_clone: true
steps:
  - name: ready
    image: naqsha
    settings:
      does: Passes once the workflows it waits for passed.
      leaves: []
      services: [https://ci.example.test/api]
      machine: [linux]
      extension: ci-needs
      why:
        services: {"https://ci.example.test/api": it reads their statuses from the CI server.}
        machine: {linux: the gate'"'"'s program is built for Linux.}
  - name: passed
    image: bash
    commands: [echo ok]'
  stand_in ci-needs 'case $1 in schema) echo "{\"properties\": {}}" ;; *) exit 0 ;; esac'
  run --separate-stderr "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 2 ready steps, all as the schema says'
  # Neither extension says its names (./ext exits 2, ci-needs prints nothing): a note for each, on
  # stderr, once, and no warning.
  assert_equal "${stderr}" "naqsha lint: note: the extension ./ext doesn't say its short names (./ext names), so lint takes any short name its workflows give
naqsha lint: note: the extension ci-needs doesn't say its short names (ci-needs names), so lint takes any short name its workflows give"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
}

@test "lint fails on a workflow with no clone and no ready step, and on a need there that reads the checkout" {
  workflow gate 'skip_clone: true
steps:
  - name: passed
    image: bash
    commands: [echo ok]'
  workflow trace 'skip_clone: true
steps:
  - name: ready
    image: naqsha
    settings:
      does: Sends the run as one trace.
      files: [trace.json]
      history: full
      extension: ./ext
      hints: {configs: {otel: otel.yaml}}
      why:
        files: {trace.json: it reads the trace from it.}
        history: it reads past commits.
        hints: {configs: {otel: it reads the collector from it.}}
  - name: trace
    image: bash
    commands: [echo sent]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --regexp '^gate\.yml: has no ready step first: .*\(with no clone, it checks what needs none'
  assert_line "trace.yml: has no clone, but its ready step's files reads the checkout, which it doesn't have: take it off, or give the workflow a clone"
  assert_line "trace.yml: has no clone, but its ready step's history reads the checkout, which it doesn't have: take it off, or give the workflow a clone"
  assert_line "trace.yml: has no clone, but its ready step's hints.configs reads the checkout, which it doesn't have: take it off, or give the workflow a clone"
  assert_line --regexp "^trace\.yml: has no clone, but its ready step's extension \(\./ext\) is a file in the checkout"
}

@test "explain says a ready step with no clone checks only what needs none" {
  workflow gate 'skip_clone: true
steps:
  - name: ready
    image: naqsha
    settings: {does: Passes once the others passed., services: [https://ci.example.test/api]}
  - name: passed
    image: bash
    commands: [echo ok]'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '  has no clone: ready checks only what needs none'
  assert_line '    service https://ci.example.test/api'
}

# cloned <name> <clone step lines> [<workflow lines>]: a workflow that clones with its own
# program: <workflow lines> (skip_clone: true when not given), the clone step, then a ready step
# whose clone setting names step:clone and whose needs read the checkout, then the test step.
cloned() {
  workflow "$1" "${3-skip_clone: true}
steps:
$2
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      clone: step:clone
      configs: {bazel: .bazelrc}
      files: [.bazelrc]
      history: full
      extension: ./ext
      reaches: {\"repos.env#E2E_REPO\": {access: read}}
      checks: {build: {does: Builds it., step: test, tool: bazel, files: every}}
      why:
        configs: {bazel: Bazel builds the tests.}
        files: {.bazelrc: the tests read it.}
        history: the tests compare the change with main.
        reaches: {\"repos.env#E2E_REPO\": the tests read it.}
  - name: test
    image: bash
    commands: [bazel test //...]"
  printf 'E2E_REPO=o/e2e\n' >"${WS}/repos.env"
}

# bats test_tags=issue:75
@test "clone step: a workflow that clones with its own program before ready passes lint, its needs read the checkout, and its checks are on the map" {
  cloned test '  - name: clone
    image: neev-clone
    settings: {depth: 0}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  refute_output --partial 'has no clone'
  refute_output --partial 'has no ready step first'
  run bash -c '"$1" explain "$2" --checks --json | jq -c ".checks[] | [.check, .workflow]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_success
  assert_output '["build","test"]'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '  steps: clone, ready, test'
  assert_line '  clone: step clone, the plugin neev-clone, before ready, starts from nothing'
  refute_line --partial 'has no clone'
}

# bats test_tags=issue:75
@test "clone step: the map says each workflow's clone: the clone step's image, Woodpecker's, or none" {
  cloned own '  - name: clone
    image: neev-clone'
  workflow plain 'steps:
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: []}
  - {name: a, image: bash, commands: [echo a]}'
  workflow gate 'skip_clone: true
steps:
  - name: ready
    image: naqsha
    settings: {does: Passes., leaves: []}
  - {name: passed, image: bash, commands: [echo ok]}'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '  clone: step clone, the plugin neev-clone, before ready, starts from nothing'
  assert_line "  clone: Woodpecker's, one commit (partial), Git LFS, submodules, starts from nothing, the branch alone"
  assert_line '  clone: none'
  run bash -c '"$1" explain "$2" --json | jq -c ".workflows[] | [.workflow, .clone.by, .clone_step, .ready.before]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_success
  assert_output '["gate",null,null,["passed"]]
["own","step:clone",{"name":"clone","image":"neev-clone"},["test"]]
["plain","woodpecker",null,["a"]]'
}

# bats test_tags=issue:75
@test "clone step: lint fails on one that isn't first, has commands, has no image, names no step, or is in a workflow without skip_clone" {
  workflow late 'skip_clone: true
steps:
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: [], clone: "step:clone"}
  - {name: clone, image: neev-clone}
  - {name: a, image: bash, commands: [echo a]}'
  cloned cmds '  - name: clone
    image: alpine:3.20
    commands: [git fetch]'
  cloned bare '  - name: clone
    settings: {depth: 0}'
  cloned twice '  - name: clone
    image: neev-clone' 'when: {event: push}'
  workflow none 'skip_clone: true
steps:
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: [], clone: "step:fetch"}
  - {name: a, image: bash, commands: [echo a]}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "late.yml: its ready step's clone names step:clone, which isn't the workflow's first step, right before ready: put clone first and ready second"
  assert_line "cmds.yml: its clone step clone has commands or an entrypoint: a clone step is a plugin step (an image and settings, no commands): run the clone program as the image itself"
  assert_line "bare.yml: its clone step clone has no image: a clone step is a plugin step, whose image is the program that clones: give it one"
  assert_line "twice.yml: its ready step's clone names step:clone, but the workflow doesn't set skip_clone: true, so Woodpecker clones it too: set skip_clone: true, or take clone off"
  assert_line "none.yml: its ready step's clone names step:fetch, which no step is: name the step that clones, or take clone off"
  # Each named clone step is skipped first, so ready is still first in those workflows.
  refute_line --regexp '^(cmds|bare|twice)\.yml: has no ready step first'
  refute_line --regexp '^(cmds|bare|twice)\.yml: has no clone'
}

# bats test_tags=issue:75
@test "clone step: lint fails when a workflow uses depends_on and its ready step doesn't wait for the clone step" {
  workflow loose 'skip_clone: true
steps:
  - {name: clone, image: neev-clone}
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: [], clone: "step:clone"}
  - {name: a, image: bash, commands: [echo a], depends_on: [ready]}'
  workflow tight 'skip_clone: true
steps:
  - {name: clone, image: neev-clone}
  - name: ready
    image: naqsha
    depends_on: [clone]
    settings: {does: Runs it., leaves: [], clone: "step:clone"}
  - {name: a, image: bash, commands: [echo a], depends_on: [ready]}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_line "loose.yml: its ready step doesn't wait for its clone step clone, so it runs before the checkout is there (once a step has depends_on, each step waits only for those it names): add clone to ready's depends_on"
  refute_line --regexp '^tight\.yml: its ready step doesn.t wait'
}

# bats test_tags=issue:75
@test "clone step: a step before ready that its clone setting doesn't name still fails as no ready step first" {
  workflow gate 'skip_clone: true
steps:
  - {name: clone, image: neev-clone}
  - name: ready
    image: naqsha
    settings:
      does: Runs it.
      leaves: []
      files: [.bazelrc]
      why: {files: {.bazelrc: it reads it.}}
  - {name: a, image: bash, commands: [echo a]}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --regexp '^gate\.yml: has no ready step first: .*clone: step:<name>\)$'
}

# mirror: a workflow that fills the cache repo-mirror, a lasting copy of the repo, and cleans it.
mirror() {
  workflow mirror 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Keeps a copy of the repo for the clones to start from.
      leaves: []
      cleans: [repo-mirror]
      makes: {caches: {repo-mirror: {note: A bare clone on the agent.}}}
      why: {cleans: {repo-mirror: it drops the old copy before it fetches again.}}
  - {name: fetch, image: bash, commands: [git fetch]}'
}

# bats test_tags=issue:80
@test "clone: explain shows each workflow's clone, read from its clone: block, the git plugin's defaults without one, a clone step's from its map, or none" {
  workflow block 'clone:
  - name: git
    image: woodpeckerci/plugin-git:2.6
    settings: {partial: false, depth: 50, lfs: false, recursive: false, merge-pull-request: true}
steps:
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: []}
  - {name: a, image: bash, commands: [echo a]}'
  workflow plain 'steps:
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: []}
  - {name: a, image: bash, commands: [echo a]}'
  workflow full 'clone:
  git:
    image: woodpeckerci/plugin-git
    settings: {partial: false}
steps:
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: []}
  - {name: a, image: bash, commands: [echo a]}'
  workflow own 'skip_clone: true
steps:
  - {name: clone, image: neev-clone}
  - name: ready
    image: naqsha
    settings:
      does: Runs it.
      leaves: []
      clone: {by: "step:clone", history: full, lfs: false, submodules: true, from: repo-mirror, merged: true}
  - {name: a, image: bash, commands: [echo a]}'
  workflow gate 'skip_clone: true
steps:
  - name: ready
    image: naqsha
    settings: {does: Passes., leaves: []}
  - {name: passed, image: bash, commands: [echo ok]}'
  mirror
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line "  clone: Woodpecker's, shallow history, no Git LFS, no submodules, starts from nothing, the change merged into its base"
  assert_line "  clone: Woodpecker's, one commit (partial), Git LFS, submodules, starts from nothing, the branch alone"
  assert_line "  clone: Woodpecker's, the whole history, Git LFS, submodules, starts from nothing, the branch alone"
  assert_line '  clone: step clone, the plugin neev-clone, before ready, the whole history, no Git LFS, submodules, starts from repo-mirror, the change merged into its base'
  assert_line '  clone: none'
  run bash -c '"$1" explain "$2" --json | jq -c ".workflows[] | select(.workflow != \"mirror\") | [.workflow, .clone]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_success
  assert_output '["block",{"by":"woodpecker","image":"woodpeckerci/plugin-git:2.6","history":"shallow","lfs":false,"submodules":false,"from":null,"merged":true}]
["full",{"by":"woodpecker","image":"woodpeckerci/plugin-git","history":"full","lfs":true,"submodules":true,"from":null,"merged":false}]
["gate",null]
["own",{"by":"step:clone","image":"neev-clone","history":"full","lfs":false,"submodules":true,"from":"repo-mirror","merged":true}]
["plain",{"by":"woodpecker","image":null,"history":"partial","lfs":true,"submodules":true,"from":null,"merged":false}]'
}

# bats test_tags=issue:80
@test "clone: the schema takes clone as a map with by, history, lfs, submodules, from and merged, and still takes step:<name>" {
  run "${NQ}" schema
  run jq -c '.properties.clone | [.type, (.properties | keys), .pattern]' <<<"${output}"
  assert_output '[["string","object"],["by","from","history","lfs","merged","submodules"],"^step:[A-Za-z0-9][A-Za-z0-9_.-]*$"]'
  mirror
  workflow block 'clone:
  - name: git
    image: woodpeckerci/plugin-git:2.6
    settings: {partial: false, depth: 50, lfs: false, recursive: false, merge-pull-request: true}
steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs it.
      leaves: []
      clone: {history: shallow, lfs: false, submodules: false, merged: true, from: repo-mirror}
  - {name: a, image: bash, commands: [echo a]}'
  workflow short 'skip_clone: true
steps:
  - {name: clone, image: neev-clone}
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: [], clone: "step:clone"}
  - {name: a, image: bash, commands: [echo a]}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_line 'naqsha lint: 3 ready steps, all as the schema says'
  # A key the map doesn't know fails.
  workflow odd 'steps:
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: [], clone: {depth: 1}}
  - {name: a, image: bash, commands: [echo a]}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --regexp "^odd\.yml: the ready step's settings aren't what the schema allows"
}

# bats test_tags=issue:80
@test "clone: the plugin reads a clone map Woodpecker hands it as JSON, and checks nothing of it" {
  plugin '{"clone": {"by": "step:clone", "history": "full", "lfs": false}, "files": [".bazelrc"]}'
  assert_success
  assert_line 'ready: file .bazelrc: in the checkout'
  refute_output --partial "doesn't know"
}

# bats test_tags=issue:80
@test "clone: lint fails on what the map says of Woodpecker's clone that its file doesn't do, a from no workflow makes, a clone map with no clone, and history: full on a shallow clone" {
  workflow says 'clone:
  - name: git
    image: woodpeckerci/plugin-git:2.6
    settings: {lfs: false}
steps:
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: [], clone: {history: full, lfs: true, submodules: true, merged: true}}
  - {name: a, image: bash, commands: [echo a]}'
  workflow far 'steps:
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: [], clone: {from: repo-mirror}}
  - {name: a, image: bash, commands: [echo a]}'
  workflow gate 'skip_clone: true
steps:
  - name: ready
    image: naqsha
    settings: {does: Passes., leaves: [], clone: {lfs: false}}
  - {name: passed, image: bash, commands: [echo ok]}'
  workflow deep 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Compares the change with main.
      leaves: []
      history: full
      why: {history: it compares the change with main.}
  - {name: a, image: bash, commands: [git log main]}'
  workflow cut 'skip_clone: true
steps:
  - {name: clone, image: neev-clone}
  - name: ready
    image: naqsha
    settings:
      does: Compares the change with main.
      leaves: []
      clone: {by: "step:clone", history: shallow}
      history: full
      why: {history: it compares the change with main.}
  - {name: a, image: bash, commands: [git log main]}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "says.yml: its ready step's clone says history: full, but Woodpecker's clone gets partial (its clone: block's partial and depth, or the git plugin's default): say partial, or change the clone: block"
  assert_line "says.yml: its ready step's clone says lfs: true, but Woodpecker's clone gets false (its clone: block's lfs, or the git plugin's default): say false, or change the clone: block"
  assert_line "says.yml: its ready step's clone says merged: true, but Woodpecker's clone gets false (its clone: block's merge-pull-request, or the git plugin's default): say false, or change the clone: block"
  refute_line --partial "says submodules"
  assert_line "far.yml: its ready step's clone starts from repo-mirror, which no workflow makes: say it under makes.caches in the workflow that fills it, or fix clone's from"
  assert_line "gate.yml: has no clone (skip_clone: true), but its ready step's clone says how it clones: take clone off, or name the step that clones (by: step:<name>)"
  assert_line "deep.yml: its ready step needs history: full, but Woodpecker's clone gets one commit (partial, the git plugin's default): set partial: false and no depth in the workflow's clone: block, or take history off"
  assert_line "cut.yml: its ready step needs history: full, but its clone step clone gets a shallow history, as its clone says: clone the whole history and say history: full under clone, or take history off"
}

@test "lint fails on a setting the schema doesn't know, naming its workflow" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings: {configs: {bazel: .bazelrc}, gadgets: [x]}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --regexp "^test\.yml: the ready step's settings aren't what the schema allows: .*gadgets"
}

@test "lint fails on a workflow with no ready step, and on a ready step that runs commands" {
  workflow plain 'steps:
  - name: test
    image: bash
    commands: [make test]'
  workflow scripted 'steps:
  - name: ready
    image: naqsha
    commands: [check things]
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --regexp '^plain\.yml: has no ready step first'
  assert_line --regexp '^scripted\.yml: its ready step has commands'
}

@test "lint fails on a secret a step gets that the ready step's secrets don't list, and passes when they do" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      secrets: &secrets
        GH_TOKEN: {from_secret: gh_token}
  - name: test
    image: bash
    environment: *secrets
    commands: [make test]
  - name: publish
    image: example.test/publish
    settings: {token: {from_secret: npm_token}}
  - name: deploy
    image: bash
    environment: {KEY: {from_secret: deploy_key}}
    commands: [make deploy]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --regexp "^test\.yml: step publish gets the secret npm_token \(from_secret\), which the ready step's secrets don't list"
  assert_line --regexp "^test\.yml: step deploy gets the secret deploy_key \(from_secret\)"
  refute_output --partial gh_token
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      secrets: &secrets
        GH_TOKEN: {from_secret: gh_token}
      why: {secrets: {GH_TOKEN: the tests read the repo through GitHub}}
  - name: test
    image: bash
    environment: *secrets
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
}

@test "explain --json gives the map as data for an agent, a secret's value never in it" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      configs: {bazel: .bazelrc}
      secrets:
        GH_TOKEN: {from_secret: gh_token}
        RAW: written-in-the-file
  - name: test
    image: bash
    environment: {GH_TOKEN: {from_secret: gh_token}}
    commands: [make test]'
  workflow gate 'skip_clone: true
steps:
  - name: passed
    image: bash
    commands: [echo ok]'
  run "${NQ}" explain "${WS}/.woodpecker" --json --base https://example.test/r/
  assert_success
  refute_output --partial written-in-the-file
  run jq -c '.base, (.workflows[] | select(.workflow == "test") | .file, .steps, .step_secrets, .ready.before,
    .ready.settings.configs, .ready.settings.secrets), (.workflows[] | select(.workflow == "gate") | [.clone, .ready])' <<<"${output}"
  assert_success
  assert_output '"https://example.test/r/"
".woodpecker/test.yml"
["ready","test"]
[{"step":"test","variable":"GH_TOKEN","from_secret":"gh_token"}]
["test"]
{"bazel":".bazelrc"}
{"GH_TOKEN":{"from_secret":"gh_token"},"RAW":"set in the file"}
[null,null]'
}

@test "agents prints what to tell a repo's coding agents: read the map, change it first, lint" {
  run "${NQ}" agents
  assert_success
  assert_line '## CI: read the map first'
  assert_output --partial 'naqsha explain --json'
  assert_output --partial 'naqsha lint'
}

@test "the program runs from a copy of its own folder alone, with nothing of the repo around it" {
  local alone="${BATS_TEST_TMPDIR}/alone" tools="${BATS_TEST_TMPDIR}/tools"
  mkdir -p "${alone}" "${tools}"
  mkdir -p "${alone}/naqsha"
  cp -RL "${NAQSHA_ROOT}/bin" "${NAQSHA_ROOT}/schema" "${alone}/naqsha/"
  alone_tools "${tools}"
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings: {does: Runs the tests., leaves: [], configs: {bazel: .bazelrc}, why: {configs: {bazel: Bazel builds the tests.}}}
  - name: test
    image: bash
    commands: [make test]'
  run env -i PATH="${tools}" HOME="${HOME}" CI_WORKSPACE="${WS}" PLUGIN_CONFIGS='{"bazel": ".bazelrc"}' \
    "${tools}/bash" "${alone}/naqsha/bin/naqsha"
  assert_success
  assert_line 'ready: config bazel: .bazelrc is in the checkout'
  run env -i PATH="${tools}" HOME="${HOME}" "${tools}/bash" "${alone}/naqsha/bin/naqsha" lint "${WS}/.woodpecker"
  assert_success
  run env -i PATH="${tools}" HOME="${HOME}" "${tools}/bash" "${alone}/naqsha/bin/naqsha" explain "${WS}/.woodpecker"
  assert_success
  assert_line '    config bazel: [.bazelrc](.bazelrc) — Bazel builds the tests.'
}

@test "a release is one file that runs alone, as the plugin and as each command" {
  local alone="${BATS_TEST_TMPDIR}/alone" tools="${BATS_TEST_TMPDIR}/tools"
  mkdir -p "${alone}" "${tools}"
  "${NAQSHA_ROOT}/build/release" 1.2.3 "${alone}/naqsha"
  alone_tools "${tools}"
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      configs: {bazel: .bazelrc}
      extension: ./ext
      widgets: [here]
      why: {configs: {bazel: Bazel builds the tests.}, widgets: {here: the tests start the widget}}
  - name: test
    image: bash
    commands: [make test]'
  run env -i PATH="${tools}" HOME="${HOME}" CI_WORKSPACE="${WS}" PLUGIN_CONFIGS='{"bazel": ".bazelrc"}' \
    "${tools}/bash" "${alone}/naqsha"
  assert_success
  assert_line 'ready: config bazel: .bazelrc is in the checkout'
  run env -i PATH="${tools}" HOME="${HOME}" "${tools}/bash" "${alone}/naqsha" lint "${WS}/.woodpecker"
  assert_success
  assert_line 'naqsha lint: 1 ready steps, all as the schema says'
  run env -i PATH="${tools}" HOME="${HOME}" "${tools}/bash" "${alone}/naqsha" version
  assert_output 1.2.3
}

@test "a release carries the repo's schema unchanged, and the repo's copy says it is dev" {
  local out="${BATS_TEST_TMPDIR}/naqsha"
  "${NAQSHA_ROOT}/build/release" 1.2.3 "${out}"
  run "${out}" schema
  assert_success
  run diff <(jq -S . <<<"${output}") <(jq -S . "${NAQSHA_ROOT}/schema/settings.schema.json")
  assert_success
  run "${NAQSHA_ROOT}/bin/naqsha" version
  assert_output dev
}

@test "a release isn't built without a version like 1.2.3" {
  run "${NAQSHA_ROOT}/build/release" v1 "${BATS_TEST_TMPDIR}/naqsha"
  assert_failure 2
  assert_output --partial usage
  assert [ ! -e "${BATS_TEST_TMPDIR}/naqsha" ]
}

@test "lint fails on settings with no keys, naming its workflow" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings: {settings: {file: config.json}}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --regexp "^test\.yml: the ready step's settings aren't what the schema allows"
}

@test "the plugin takes does and why as the map's, checks the needs alone, and hands the extension neither" {
  cat >"${WS}/ext" <<'EXT'
#!/usr/bin/env bash
case $1 in
  schema) echo '{"properties": {"widgets": {"type": "array", "items": {"type": "string"}}}}' ;;
  check) jq -r '"ext: handed \(.needs | keys | join(","))"' ;;
  *) exit 2 ;;
esac
EXT
  plugin '{"does": "Runs the tests.", "configs": {"bazel": ".bazelrc"}, "extension": "./ext", "widgets": ["here"],
    "why": {"configs": {"bazel": "Bazel builds the tests."}, "widgets": {"here": "the tests start it"}}}'
  assert_success
  assert_line 'ready: config bazel: .bazelrc is in the checkout'
  assert_line 'ext: handed widgets'
  assert_line 'ready: test has all it needs'
}

@test "lint fails on a ready step that doesn't say what its workflow does, or has a need with no reason, naming each" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      configs: {bazel: .bazelrc}
      files: [.bazelrc]
      history: full
      secrets: {GH_TOKEN: {from_secret: gh_token}}
      hints: {services: [https://traces.example.test]}
      why: {configs: {bazel: Bazel builds the tests.}, history: "  "}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "test.yml: its ready step doesn't say what the workflow does: add does, one plain sentence on what its steps do"
  assert_line "test.yml: the ready step's need files[\".bazelrc\"] has no reason: add why.files[\".bazelrc\"], a plain sentence on why the steps need it"
  assert_line --regexp "^test\.yml: the ready step's need history has no reason: "
  assert_line --regexp "^test\.yml: the ready step's need secrets\.GH_TOKEN has no reason: "
  assert_line --regexp "^test\.yml: the ready step's need hints\.services\[\"https://traces\.example\.test\"\] has no reason: "
  refute_line --partial 'configs.bazel'
  refute_line --partial "aren't what the schema allows"
}

@test "lint fails on a reason that names no need the ready step has, so a need taken off takes its reason with it" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      configs: {bazel: .bazelrc}
      why: {configs: {bazel: Bazel builds the tests., shellcheck: ShellCheck checks the scripts.}}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output "test.yml: the ready step's why.configs.shellcheck names no need it has: take it off why, or add the need"
}

@test "explain says what each workflow does, and each need's reason beside it" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests on the files a change touched.
      configs: {bazel: .bazelrc}
      history: full
      uses: {runners: 2}
      leaves: [report]
      secrets: {GH_TOKEN: {from_secret: gh_token}}
      hints: {services: [https://traces.example.test]}
      why:
        configs: {bazel: Bazel builds the tests.}
        history: the tests compare the change with main.
        uses: {runners: the tests run in two runners at once.}
        leaves: {report: the next step posts it.}
        secrets: {GH_TOKEN: the tests read the repo through GitHub.}
        hints: {services: {"https://traces.example.test": each step sends its trace there.}}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" explain "${WS}/.woodpecker" --base https://example.test/r/
  assert_success
  assert_line '  does: Runs the tests on the files a change touched.'
  assert_line "    secret GH_TOKEN, Woodpecker's gh_token — the tests read the repo through GitHub."
  assert_line '    config bazel: [.bazelrc](https://example.test/r/.bazelrc) — Bazel builds the tests.'
  assert_line '    history: the clone has the whole history — the tests compare the change with main.'
  assert_line '    uses runners: 2 — the tests run in two runners at once.'
  assert_line '    leaves report — the next step posts it.'
  assert_line '    service https://traces.example.test (the steps run without it) — each step sends its trace there.'
}

@test "explain --json gives each workflow's does and each need with its reason, null where it has none" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      configs: {bazel: .bazelrc}
      files: [.bazelrc]
      why: {configs: {bazel: Bazel builds the tests.}}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" explain "${WS}/.woodpecker" --json
  assert_success
  run jq -c '.workflows[0].ready | .does, .needs' <<<"${output}"
  assert_output '"Runs the tests."
[{"need":"configs.bazel","path":["configs","bazel"],"why":"Bazel builds the tests."},{"need":"files[\".bazelrc\"]","path":["files",".bazelrc"],"why":null}]'
}

@test "lint names a reason given as a list, and still checks the workflows after it" {
  workflow a 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      files: [a.txt, a.txt]
      why: {files: [a reason in a list]}
  - name: test
    image: bash
    commands: [make test]'
  workflow b 'steps:
  - name: ready
    image: naqsha
    settings: {configs: {bazel: .bazelrc}}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  refute_output --partial 'jq: error'
  assert_line "a.yml: the ready step's why.files[0] names no need it has: take it off why, or add the need"
  assert_equal "$(grep -c 'need files\["a.txt"\] has no reason' <<<"${output}")" 1
  assert_line --regexp "^b\.yml: its ready step doesn't say what the workflow does"
  assert_line --regexp "^b\.yml: the ready step's need configs\.bazel has no reason"
}

@test "explain shows a workflow whose does isn't a sentence, without it" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings: {does: 5, configs: {bazel: .bazelrc}}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" explain "${WS}/.woodpecker" --base https://example.test/r/
  assert_success
  refute_line --partial 'does:'
  assert_line '    config bazel: [.bazelrc](https://example.test/r/.bazelrc)'
}

# ci_ext: an extension that names paths of its own: a directory and a file.
ci_ext() {
  mkdir -p "${WS}/tools" "${WS}/ci/steps"
  cat >"${WS}/tools/ci-ext" <<'EXT'
#!/usr/bin/env bash
case $1 in
  schema) echo '{"properties": {}}' ;;
  paths) printf '%s\n' ci/steps/ ./dagger.lock ;;
  *) exit 2 ;;
esac
EXT
  chmod +x "${WS}/tools/ci-ext"
}

@test "paths lists what the CI process depends on: the map, each file a need names, the extension and its own paths" {
  ci_ext
  mkdir -p "${WS}/schemas"
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      configs: {bazel: [.bazelrc, ci/bazelrc], shellcheck: .shellcheckrc}
      files: ["odd[1].txt", schemas]
      settings: {file: config.json, schema: config.schema.json, keys: [a]}
      extension: tools/ci-ext
      hints: {files: [notes.md]}
  - name: test
    image: bash
    commands: [make test]'
  workflow other 'steps:
  - name: ready
    image: naqsha
    settings: {does: Runs the rest., configs: {bazel: .bazelrc}, extension: ./ext}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" paths "${WS}/.woodpecker"
  assert_success
  assert_output '.bazelrc
.shellcheckrc
.woodpecker/**
ci/bazelrc
ci/steps/**
config.json
config.schema.json
dagger.lock
ext
notes.md
odd\[1\].txt
schemas/**
tools/ci-ext'
}

@test "touches says whether a change touches the CI process, from the paths given or Woodpecker's CI_PIPELINE_FILES" {
  ci_ext
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings: {does: Runs the tests., configs: {bazel: .bazelrc}, extension: tools/ci-ext}
  - name: test
    image: bash
    commands: [make test]'
  cd "${WS}"
  run "${NQ}" touches README.md src/main.c
  assert_failure 1
  assert_output "naqsha touches: none of the 2 changed paths is the CI process's"
  run "${NQ}" touches README.md ci/steps/Dockerfile
  assert_success
  assert_output "naqsha touches: ci/steps/Dockerfile is the CI process's (ci/steps/**)"
  CI_PIPELINE_FILES='["src/main.c", ".woodpecker/test.yml"]' run "${NQ}" touches
  assert_success
  assert_output "naqsha touches: .woodpecker/test.yml is the CI process's (.woodpecker/**)"
  CI_PIPELINE_FILES='[]' run "${NQ}" touches
  assert_success
  assert_output --partial 'no list of the changed paths'
}

@test "lint fails on a trigger: ci-changes workflow whose when isn't the CI process's paths, and paths --write sets it" {
  workflow test '# The map check: nightly, and when CI changes.
when:
  - event: cron
    cron: nightly
steps:
  - name: ready
    image: naqsha
    settings:
      does: Checks the map.
      leaves: []
      trigger: ci-changes
      configs: {bazel: .bazelrc}
      why: {configs: {bazel: Bazel builds the tests.}}
  - name: test
    image: bash
    commands: [make test]  # the slow one'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output "test.yml: its ready step says trigger: ci-changes, but its when has no push or pull_request event, so a change to the CI process doesn't run it: add one with path.include the CI process's paths (naqsha paths --write sets it)"
  run "${NQ}" paths "${WS}/.woodpecker" --write
  assert_success
  assert_output 'naqsha paths: test.yml runs on a push or pull request only when it changes one of 2 paths'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  run grep -c -e '^# The map check' -e 'cron: nightly' -e '# the slow one' "${WS}/.woodpecker/test.yml"
  assert_output 3
  run yq -o=json -I=0 '.when' "${WS}/.woodpecker/test.yml"
  assert_output '[{"event":"cron","cron":"nightly"},{"event":["push","pull_request"],"path":{"include":[".bazelrc",".woodpecker/**"]}}]'
  run "${NQ}" paths "${WS}/.woodpecker" --write
  assert_success
  assert_output ''
  # A need added without its path: lint names it; one the list has that isn't a need: too.
  yq -i '.steps[0].settings.files = ["a.txt"] | .steps[0].settings.why.files = {"a.txt": "the tests read it"}
    | .when[1].path.include += ["old.txt"]' "${WS}/.woodpecker/test.yml"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output "test.yml: a when on push or pull_request doesn't have the CI process's paths as its path.include; it lacks a.txt; it names old.txt, not the CI process's (naqsha paths --write sets it)"
}

@test "lint fails on a trigger: ci-changes workflow with no when, which runs on every change" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings: {does: Checks the map., leaves: [], trigger: ci-changes}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output --regexp "^test\.yml: its ready step says trigger: ci-changes, but it has no when, so it runs on every change"
  run "${NQ}" paths "${WS}/.woodpecker" --write
  run yq -o=json -I=0 '.when' "${WS}/.woodpecker/test.yml"
  assert_output '[{"event":["push","pull_request"],"path":{"include":[".woodpecker/**"]}},{"event":["cron","manual"]}]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
}

@test "explain says a trigger: ci-changes workflow runs only when the CI process changes; the plugin takes trigger and hands the extension none" {
  workflow test 'when: [{event: [push, pull_request], path: {include: [.woodpecker/**]}}]
steps:
  - name: ready
    image: naqsha
    settings: {does: Checks the map., trigger: ci-changes}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '  runs on push, pull_request, when one of these changes: .woodpecker/**'
  assert_line "  its file list: the CI process's paths (trigger: ci-changes; naqsha paths)"
  plugin '{"does": "Checks the map.", "trigger": "ci-changes", "extension": "./ext", "widgets": ["here"]}'
  assert_success
  assert_line 'ready: widget:here: ok'
  assert_line 'ready: test has all it needs'
}

# tools_image: Neev's tools-image workflow, as files: the image's Dockerfile and the lock file its
# tool is pinned in, and the script its build step runs, which runs the Python program after it.
tools_image() {
  mkdir -p "${WS}/ci/executor"
  printf 'FROM scratch\n' >"${WS}/ci/executor/Dockerfile"
  printf 'crane 0.20\n' >"${WS}/ci/executor/tools.lock"
  printf '#!/usr/bin/env bash\npython3 executor_image.py\n' >"${WS}/ci/executor-image.sh"
  printf 'print("built")\n' >"${WS}/executor_image.py"
  workflow tools-image 'when:
  - event: [push, pull_request]
    path: {include: [ci/executor/**, old.txt]}
steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the tools image.
      leaves: []
      trigger: own-changes
      makes:
        images:
          tools: {build: ci/executor/Dockerfile, holds: {crane: ci/executor/tools.lock}}
      runs: {build: [ci/executor-image.sh, executor_image.py]}
  - name: build
    image: bash
    commands: [ci/executor-image.sh]'
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      files: [.bazelrc]
      why: {files: {.bazelrc: Bazel reads it.}}
  - name: test
    image: bash
    commands: [make test]'
}

@test "trigger: own-changes takes a workflow's file list from its own needs: paths <workflow> prints it, --write sets it, lint fails when it drifts" {
  tools_image
  run "${NQ}" paths "${WS}/.woodpecker" tools-image
  assert_success
  assert_output '.woodpecker/tools-image.yml
ci/executor-image.sh
ci/executor/Dockerfile
ci/executor/tools.lock
executor_image.py'
  run "${NQ}" paths "${WS}/.woodpecker" test.yml
  assert_output '.bazelrc
.woodpecker/test.yml'
  run "${NQ}" paths "${WS}/.woodpecker" nope
  assert_failure 2
  assert_output 'naqsha: no workflow nope in '"${WS}"'/.woodpecker'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output "tools-image.yml: a when on push or pull_request doesn't have the paths its own needs name as its path.include; it lacks .woodpecker/tools-image.yml, ci/executor-image.sh, ci/executor/Dockerfile, ci/executor/tools.lock, executor_image.py; it names ci/executor/**, old.txt, which none of its own needs name (naqsha paths --write sets it)"
  run "${NQ}" paths "${WS}/.woodpecker" --write
  assert_success
  assert_output 'naqsha paths: tools-image.yml runs on a push or pull request only when it changes one of the 5 paths its own needs name'
  run yq -o=json -I=0 '.when' "${WS}/.woodpecker/tools-image.yml"
  assert_output '[{"event":["push","pull_request"],"path":{"include":[".woodpecker/tools-image.yml","ci/executor-image.sh","ci/executor/Dockerfile","ci/executor/tools.lock","executor_image.py"]}}]'
  run yq -o=json -I=0 '.when' "${WS}/.woodpecker/test.yml"
  assert_output 'null'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 2 ready steps, all as the schema says'
  # A need added without its path: lint names it, as for ci-changes.
  yq -i '.steps[0].settings.configs = {"crane": "ci/crane.yaml"} | .steps[0].settings.why.configs = {"crane": "crane reads it"}' "${WS}/.woodpecker/tools-image.yml"
  : >"${WS}/ci/crane.yaml"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output --partial "tools-image.yml: a when on push or pull_request doesn't have the paths its own needs name as its path.include; it lacks ci/crane.yaml (naqsha paths --write sets it)"
  # Naming the workflow writes only it.
  run "${NQ}" paths "${WS}/.woodpecker" tools-image --write
  assert_output 'naqsha paths: tools-image.yml runs on a push or pull request only when it changes one of the 6 paths its own needs name'
  run "${NQ}" paths "${WS}/.woodpecker" test --write
  assert_success
  assert_output "naqsha paths: test.yml's ready step says no trigger: ci-changes or own-changes, so its when is left as it is"
}

@test "trigger: own-changes with no when gets one, and lint says so first" {
  tools_image
  yq -i 'del(.when)' "${WS}/.woodpecker/tools-image.yml"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output "tools-image.yml: its ready step says trigger: own-changes, but it has no when, so it runs on every change: give it a when on push and pull_request with path.include the paths its own needs name (naqsha paths --write sets it)"
  run "${NQ}" paths "${WS}/.woodpecker" --write
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
}

@test "lint warns on a path.include written by hand in a workflow with no trigger, and not once it says trigger: by-hand" {
  workflow test 'when:
  - event: pull_request
    path: {include: [src/**]}
steps:
  - name: ready
    image: naqsha
    settings: {does: Runs the tests., leaves: []}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_output "test.yml: warning: its when has a path.include written by hand, and its ready step says no trigger, so nothing checks the list against the files its steps use: say trigger: own-changes to take it from its own needs (naqsha paths --write), or trigger: by-hand to keep it as a choice
naqsha lint: 1 ready steps, all as the schema says"
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_line '  runs on pull_request, when one of these changes: src/**'
  assert_line '  its file list: written by hand, and nothing checks it (no trigger)'
  yq -i '.steps[0].settings.trigger = "by-hand"' "${WS}/.woodpecker/test.yml"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 1 ready steps, all as the schema says'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_line '  its file list: written by hand, as a choice (trigger: by-hand)'
  run "${NQ}" paths "${WS}/.woodpecker" --write
  assert_output ''
}

@test "explain says when every workflow runs, a ready step or none: each event, its branch, its file list or every change" {
  tools_image
  workflow nightly 'when:
  - event: [push]
    branch: main
    path: {include: [src/**], exclude: [src/docs/**]}
  - event: cron
    cron: nightly
steps:
  - name: trace
    image: bash
    commands: [make trace]'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '  runs on push, on branch main, when one of these changes: src/**, unless only these change: src/docs/**'
  assert_line '  runs on cron'
  assert_line '  runs on push, pull_request, when one of these changes: ci/executor/**, old.txt'
  assert_line '  its file list: the paths its own needs name (trigger: own-changes; naqsha paths tools-image)'
  assert_line '  runs on every event, on every change (it has no when)'
  run "${NQ}" explain "${WS}/.woodpecker" --json
  assert_success
  run jq -c '.workflows[] | {workflow, trigger, when}' <<<"${output}"
  assert_output '{"workflow":"nightly","trigger":null,"when":[{"events":["push"],"on_change":true,"branch":"main","paths":["src/**"],"exclude":["src/docs/**"]},{"events":["cron"],"on_change":false}]}
{"workflow":"test","trigger":null,"when":[{"events":null,"on_change":true,"paths":null}]}
{"workflow":"tools-image","trigger":"own-changes","when":[{"events":["push","pull_request"],"on_change":true,"paths":["ci/executor/**","old.txt"]}]}'
}

@test "lint fails on a ready step that doesn't say what its steps leave, and on a thing left that nothing cleans on a schedule" {
  workflow build 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the project.
      leaves: [build-cache, steps-image, logs]
      why: {leaves: {build-cache: the outputs stay., steps-image: each key is published., logs: the logs stay.}}
  - name: build
    image: bash
    commands: [make]'
  workflow prune 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Prunes the images.
      leaves: []
      cleans: [steps-image, gone]
      why: {cleans: {steps-image: it deletes old images., gone: it clears what was.}}
  - name: prune
    image: bash
    commands: [prune]'
  workflow quiet 'steps:
  - name: ready
    image: naqsha
    settings: {does: Says hello.}
  - name: hello
    image: bash
    commands: [echo hi]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "quiet.yml: its ready step doesn't say what its steps leave behind: add leaves, [] when they leave nothing, else each thing, with a workflow that cleans it"
  assert_line "build.yml: its steps leave build-cache, which no workflow cleans: list it under cleans in a workflow that runs on a cron, or in this one, or under keeps when it stays on purpose"
  assert_line "build.yml: its steps leave logs, which no workflow cleans: list it under cleans in a workflow that runs on a cron, or in this one, or under keeps when it stays on purpose"
  assert_line "build.yml: its steps leave steps-image, which only prune.yml cleans, on no cron: give that workflow a cron event, so it is cleared on a schedule"
  assert_line "prune.yml: its ready step cleans gone, which no workflow leaves: take it off cleans, or add it to the leaves of the workflow that makes it"
}

@test "lint passes a thing left that a cron workflow cleans, or that its own workflow does; explain shows both" {
  workflow build 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the project.
      leaves: [build-cache, scratch]
      cleans: [scratch]
      why:
        leaves: {build-cache: the outputs stay., scratch: the steps write a scratch folder.}
        cleans: {scratch: the last step removes it.}
  - name: build
    image: bash
    commands: [make]'
  workflow prune 'when:
  - event: cron
    cron: nightly
steps:
  - name: ready
    image: naqsha
    settings:
      does: Prunes the caches.
      leaves: []
      cleans: [build-cache]
      why: {cleans: {build-cache: it drops outputs older than a week.}}
  - name: prune
    image: bash
    commands: [prune]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 2 ready steps, all as the schema says'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '    leaves build-cache — the outputs stay.'
  assert_line '    cleans build-cache — it drops outputs older than a week.'
}

@test "keeps: a thing kept on purpose needs no cleaner; explain shows it apart from what is left, and --json carries it" {
  workflow release 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Publishes the release.
      leaves: [scratch]
      keeps: [release, version-tag]
      cleans: [scratch]
      why:
        leaves: {scratch: the steps write a scratch folder.}
        keeps: {release: Each release stays published for its users., version-tag: The tag marks the commit each release was built from.}
        cleans: {scratch: the last step removes it.}
  - name: publish
    image: bash
    commands: [make release]'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 1 ready steps, all as the schema says'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '    leaves scratch — the steps write a scratch folder.'
  assert_line '    keeps release, on purpose: nothing cleans it — Each release stays published for its users.'
  assert_line '    keeps version-tag, on purpose: nothing cleans it — The tag marks the commit each release was built from.'
  refute_line --partial 'leaves release'
  run "${NQ}" explain --json "${WS}/.woodpecker"
  assert_success
  run jq -c '.workflows[0].ready | [.settings.keeps, [.needs[] | select(.path[0] == "keeps") | .need]]' <<<"${output}"
  assert_output '[["release","version-tag"],["keeps.release","keeps.version-tag"]]'
}

@test "lint fails on a workflow that cleans a thing some workflow keeps, and on a name both left and kept" {
  workflow release 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Publishes the release.
      leaves: [release-notes]
      keeps: [release, release-notes]
      why:
        leaves: {release-notes: the notes stay.}
        keeps: {release: it stays published., release-notes: they stay published.}
  - name: publish
    image: bash
    commands: [make release]'
  workflow prune 'when:
  - event: cron
    cron: nightly
steps:
  - name: ready
    image: naqsha
    settings:
      does: Prunes old releases.
      leaves: []
      cleans: [release]
      why: {cleans: {release: it deletes old releases.}}
  - name: prune
    image: bash
    commands: [prune]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "prune.yml: its ready step cleans release, which release.yml keeps on purpose: take it off cleans, or off keeps"
  assert_line "release.yml: its steps leave release-notes, which release.yml keeps on purpose: a thing is either cleaned or kept, so take it off leaves or off keeps"
  refute_line --partial 'which no workflow'
}

@test "the plugin takes leaves, keeps and cleans as the map's, with no extension, even leaves: [] handed over empty" {
  plugin '{"leaves": [], "keeps": ["release"], "cleans": ["cache"], "configs": {"bazel": ".bazelrc"}}'
  assert_success
  assert_line 'ready: test has all it needs'
}

@test "limits: the ready step hands each step's time limit to the steps, in seconds, in the settings file" {
  plugin '{"limits": {"time": "1h30m"}}'
  assert_success
  assert_line 'ready: limits: 5400s each step, in .naqsha/settings.json for the steps after ready'
  run jq -c . "${WS}/.naqsha/settings.json"
  assert_output '{"limits":{"time":5400}}'
}

@test "limits by step name join the settings the ready step hands over, in the file its to names" {
  printf '%s' '{"repo": "o/r"}' >"${WS}/config.json"
  plugin '{"settings": {"file": "config.json", "keys": ["repo"], "to": "out/run.json"}, "limits": {"time": {"lint": "30m", "test": "90s"}}}'
  assert_success
  assert_line 'ready: limits: lint 1800s, test 90s, in out/run.json for the steps after ready'
  run jq -c . "${WS}/out/run.json"
  assert_output '{"repo":"o/r","limits":{"time":{"lint":1800,"test":90}}}'
}

@test "lint fails on a time limit for a step that isn't there, a limit under hints, and a time that isn't a duration" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      limits: {time: {test: 30m, lint: 10m}}
      hints: {limits: {time: 5m}}
      why: {limits: {time: the tests must not hang the runner.}, hints: {limits: {time: a hint.}}}
  - name: test
    image: bash
    commands: [make test]'
  workflow slow 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the slow tests.
      leaves: []
      limits: {time: 30}
      why: {limits: {time: the tests must not hang the runner.}}
  - name: test
    image: bash
    commands: [make slow]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "test.yml: its ready step's limits.time names lint, which no step after ready is: name one of test"
  assert_line "test.yml: its ready step has limits under hints: a step keeps to its limits or not; put them at the top of its settings"
  assert_line --regexp "^slow\.yml: the ready step's settings aren't what the schema allows: "
}

@test "lint passes a time limit with its reason, and explain shows it" {
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      limits: {time: {test: 30m}}
      why: {limits: {time: the tests must not hang the runner.}}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '    limit time: test 30m — the tests must not hang the runner.'
}

# chain: a step's programs, three hops deep: tools/ci calls ci/step.sh's lint, which runs ci/steps/.
chain() {
  mkdir -p "${WS}/tools" "${WS}/ci/steps"
  printf '#!/bin/sh\n# step: runs ci/step.sh\nexec ci/step.sh "$@"\n' >"${WS}/tools/ci"
  printf '#!/bin/sh\nlint() { sh ci/steps/lint.sh; }\n"$@"\n' >"${WS}/ci/step.sh"
  printf 'echo lint\n' >"${WS}/ci/steps/lint.sh"
}

@test "lint passes a runs chain whose every hop holds, and explain and paths show it" {
  chain
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Lints the code.
      leaves: []
      runs: {lint: ["tools/ci: step", "ci/step.sh: lint", ci/steps/]}
  - name: lint
    image: bash
    commands: [tools/ci step lint 30]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_line '  step lint runs: tools/ci: step → ci/step.sh: lint → ci/steps/'
  run "${NQ}" paths "${WS}/.woodpecker"
  assert_success
  assert_line 'tools/ci'
  assert_line 'ci/step.sh'
  assert_line 'ci/steps/**'
}

@test "paths counts a file a step's commands run, with no runs said" {
  chain
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings: {does: Lints the code., leaves: []}
  - name: lint
    image: bash
    commands: ["./tools/ci step lint 30", "echo done"]'
  run "${NQ}" paths "${WS}/.woodpecker"
  assert_success
  assert_line 'tools/ci'
  refute_line 'ci/step.sh'
}

@test "lint fails on a runs chain that no longer holds: a file gone, a name renamed, a broken link, a step not there" {
  chain
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Lints the code.
      leaves: []
      runs:
        lint: ["tools/ci: step", "ci/step.sh: check", ci/other.sh]
        test: [ci/step.sh]
        unit: [ci/gone/]
  - name: lint
    image: bash
    commands: [tools/ci step lint 30]
  - name: unit
    image: bash
    commands: [make unit]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "test.yml: step lint runs ci/step.sh: check, but ci/step.sh doesn't say check: fix runs to the name it has now"
  assert_line "test.yml: step lint runs ci/other.sh, which isn't in the checkout: fix runs, or add it"
  assert_line "test.yml: its ready step's runs names test, which no step after ready is: name one of lint, unit"
  assert_line "test.yml: step unit runs ci/gone/, which matches nothing in the checkout: fix runs, or add it"
  printf '#!/bin/sh\nexec ci/run.sh "$@"\n' >"${WS}/tools/ci"
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Lints the code.
      leaves: []
      runs: {lint: [tools/ci, "ci/step.sh: lint"], other: [ci/step.sh]}
  - name: lint
    image: bash
    commands: [tools/ci step lint 30]
  - name: other
    image: bash
    commands: [make other]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "test.yml: step lint runs tools/ci then ci/step.sh: lint, but tools/ci names neither step.sh nor lint: fix runs to the chain the code has now"
  assert_line "test.yml: step other's commands don't name ci/step.sh, the first program its runs says it goes through: fix runs, or the commands"
}

# plugin_step <image>: a workflow whose one step is a plugin step with that image, no commands, and
# a chain that starts at tools/ci.
plugin_step() {
  workflow test "steps:
  - name: ready
    image: naqsha
    settings:
      does: Sends the trace.
      leaves: []
      runs: {trace: [tools/ci, 'ci/step.sh: lint']}
  - name: trace
    image: $1
    settings: {level: info}"
}

@test "lint passes a plugin step's runs chain whose first program is its image, with or without a registry and a tag" {
  chain
  local image
  for image in ci ghcr.io/acme/ci:v1.2; do
    plugin_step "${image}"
    run "${NQ}" lint "${WS}/.woodpecker"
    assert_success
  done
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_line '  step trace runs: tools/ci → ci/step.sh: lint'
}

@test "lint fails on a plugin step's runs chain whose first program isn't its image, and still checks the later hops" {
  chain
  plugin_step ci-trace
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "test.yml: step trace has no commands, and its image, ci-trace, isn't ci, the first program its runs says it goes through: fix runs, or the image"
  printf '#!/bin/sh\nexec ci/run.sh "$@"\n' >"${WS}/tools/ci"
  plugin_step ci
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "test.yml: step trace runs tools/ci then ci/step.sh: lint, but tools/ci names neither step.sh nor lint: fix runs to the chain the code has now"
}

# moving <moves YAML lines>: tools.yml, its extension ./ext-names (which declares the service
# engine, the image tools and the cache source cache), with the service engine, a registry under
# reaches, and the moves given, for its one step after ready, build.
moving() {
  names_ext
  names_flow tools '      services: [engine]
      secrets: {DOCKER_PASSWORD: {from_secret: docker}}
      reaches: {docker.io/o/app: {access: write, token: DOCKER_PASSWORD}}
      why: {services: {engine: the steps use it}, secrets: {DOCKER_PASSWORD: it pushes the image.}, reaches: {docker.io/o/app: it pushes the image.}}
      moves:
'"$1"
}

# bats test_tags=issue:81
@test "moves: the schema takes each move's what, to and sends, and refuses a sends other than all or missing" {
  moving '        build:
          - {what: repo, to: engine, sends: missing}
          - {what: "image:tools", to: docker.io/o/app, sends: all}
          - {what: files, to: engine, sends: all}
          - {what: "cache:cache", to: engine, sends: missing}
          - {what: sources, to: engine, sends: missing}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  local bad
  for bad in '{what: repo, to: engine, sends: some}' '{what: repo, to: engine}' '{what: repo, to: engine, sends: all, size: 3}'; do
    moving "        build: [${bad}]"
    run "${NQ}" lint "${WS}/.woodpecker"
    assert_failure 1
    assert_line --partial "tools.yml: the ready step's settings aren't what the schema allows"
  done
}

# bats test_tags=issue:81
@test "moves: explain prints each step's moves on its lines, and --json has them" {
  moving '        build:
          - {what: repo, to: engine, sends: missing}
          - {what: "image:tools", to: docker.io/o/app, sends: all}
          - {what: files, to: engine, sends: all}
          - {what: "cache:cache", to: engine, sends: missing}'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '  step build moves the repo to engine: only what it lacks'
  assert_line '  step build moves the image tools to docker.io/o/app: all of it, each run'
  assert_line '  step build moves the files its work reads to engine: all of it, each run'
  assert_line '  step build moves the cache cache to engine: only what it lacks'
  run "${NQ}" explain --json "${WS}/.woodpecker"
  assert_success
  run jq -c '[.workflows[] | .ready.moves // empty]' <<<"${output}"
  assert_output '[{"build":[{"what":"repo","to":"engine","sends":"missing"},{"what":"image:tools","to":"docker.io/o/app","sends":"all"},{"what":"files","to":"engine","sends":"all"},{"what":"cache:cache","to":"engine","sends":"missing"}]}]'
}

# bats test_tags=issue:81
@test "moves: lint fails on a step not there, a to neither services nor reaches lists, and an image or cache the map doesn't have" {
  moving '        test: [{what: repo, to: engine, sends: all}]
        build:
          - {what: repo, to: runners, sends: missing}
          - {what: "image:toolz", to: engine, sends: missing}
          - {what: "cache:cash", to: engine, sends: missing}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "tools.yml: its ready step's moves names test, which no step after ready is: name one of build"
  assert_line "tools.yml: step build moves repo to runners, which neither its ready step's services nor its reaches lists: add it to one of them, or fix the name"
  assert_line "tools.yml: step build moves the image toolz, which no workflow makes, its ready step's images don't list, and its extension (./ext-names) doesn't declare: fix the name, or say it under makes.images in the workflow that builds it"
  assert_line "tools.yml: step build moves the cache cash, which no workflow makes and its extension (./ext-names) doesn't declare as a source: fix the name, or say it under makes.caches in the workflow that fills it"
  refute_output --partial 'moves repo to engine'
}

# image: the steps image's files, and the workflow that builds it.
image() {
  mkdir -p "${WS}/ci/steps"
  printf 'FROM ubuntu\n' >"${WS}/ci/steps/Dockerfile"
  printf 'schemaVersion: 2.0.0\n' >"${WS}/ci/steps/structure.yaml"
  printf '7.4.0\n' >"${WS}/.bazelversion"
  workflow steps-image 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the steps image.
      leaves: []
      makes:
        images:
          steps:
            build: ci/steps/Dockerfile
            holds: {bazel: .bazelversion, jq: ci/steps/Dockerfile}
            lacks: [browsers, extra language runtimes]
            test: ci/steps/structure.yaml
            note: Close to GitHub'"'"'s ubuntu-latest.
  - name: build
    image: bash
    commands: [docker build -f ci/steps/Dockerfile .]'
}

@test "lint passes an image a workflow makes and others start by its name; explain shows its spec, paths its files" {
  image
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      images: [steps]
      why: {images: {steps: the tests run in it.}}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker" --base https://example.test/r/
  assert_line '  makes image steps: built from [ci/steps/Dockerfile](https://example.test/r/ci/steps/Dockerfile)'
  assert_line '    holds bazel, pinned in [.bazelversion](https://example.test/r/.bazelversion)'
  assert_line '    lacks browsers'
  assert_line '    checked by [ci/steps/structure.yaml](https://example.test/r/ci/steps/structure.yaml)'
  assert_line "    Close to GitHub's ubuntu-latest."
  run "${NQ}" paths "${WS}/.woodpecker"
  assert_line 'ci/steps/Dockerfile'
  assert_line 'ci/steps/structure.yaml'
  assert_line '.bazelversion'
}

@test "lint fails on an image no workflow makes, one made twice, and a makes file that isn't there" {
  image
  rm "${WS}/ci/steps/structure.yaml"
  workflow again 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds it again.
      leaves: []
      makes: {images: {steps: {build: ci/steps/Dockerfile}}}
  - name: build
    image: bash
    commands: [docker build .]'
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      images: [tools]
      why: {images: {tools: the tests run in it.}}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "steps: made by more than one workflow (again.yml, steps-image.yml): one makes it, the others start it by its name"
  assert_line "test.yml: its steps start the image tools, which no workflow makes: say it under makes.images in the workflow that builds it, or give it with its registry"
  assert_line "steps-image.yml: its ready step's makes names ci/steps/structure.yaml, which isn't in the checkout: fix it, or add the file"
}

@test "the plugin notes an image a workflow makes, with no extension, and takes makes as the map's" {
  plugin '{"images": ["steps"], "makes": {"images": {"tools": {"build": "Dockerfile"}}}}'
  assert_success
  assert_line 'ready: note: image steps: one a workflow on the map makes (makes.images); not checked here'
  assert_line 'ready: test has all it needs'
}

@test "builder: ready picks native when docker answers, and hands it to the steps in the settings file, beside the limits" {
  # Issue: #25
  stand_in podman 'exit 125'
  stand_in docker '[[ $1 == info ]]'
  plugin '{"limits": {"time": "10m"}, "makes": {"images": {"steps": {"build": "Dockerfile", "builder": ["native", "dagger"]}}}}'
  assert_success
  assert_line 'ready: builder steps: native (docker), the first of native, dagger that works here, in .naqsha/settings.json for the steps after ready'
  run jq -c . "${WS}/.naqsha/settings.json"
  assert_output '{"limits":{"time":600},"builders":{"steps":{"builder":"native","program":"docker"}}}'
}

@test "builder: with no podman or docker answering, ready picks the next tool the extension says works, and says why" {
  # Issue: #25
  stand_in podman 'exit 125'
  stand_in docker 'exit 1'
  plugin '{"extension": "./ext", "makes": {"images": {"steps": {"build": "Dockerfile", "builder": ["native", "dagger"]}}}}'
  assert_success
  assert_line "ready: builder steps: dagger (a Dagger engine answers), the first of native, dagger that works here (native: podman doesn't answer (podman info), docker doesn't answer (docker info)), in .naqsha/settings.json for the steps after ready"
  run jq -c . "${WS}/.naqsha/settings.json"
  assert_output '{"builders":{"steps":{"builder":"dagger"}}}'
}

@test "builder: when no tool on the list works, ready fails, naming each and why, and hands over no choice" {
  # Issue: #25
  stand_in podman 'exit 125'
  stand_in docker 'exit 1'
  export FAKE_DAGGER=down
  plugin '{"extension": "./ext", "makes": {"images": {"steps": {"build": "Dockerfile", "builder": ["native", "dagger"]}}}}'
  assert_failure 1
  assert_line "ready: MISSING builder steps: none of native, dagger works here (native: podman doesn't answer (podman info), docker doesn't answer (docker info); dagger: no Dagger engine answers). To fix it: Make one of them work on this agent (podman or docker for native), or change the image's builder list."
  assert_line "ready: test doesn't run: 1 of its needs missing: builder steps"
  assert [ ! -e "${WS}/.naqsha/settings.json" ]
}

@test "builder: lint fails on one only an extension checks where there's no extension; explain shows the list" {
  # Issue: #25
  image
  yq -i '.steps[0].settings.makes.images.steps.builder = ["native"]' "${WS}/.woodpecker/steps-image.yml"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker" --base https://example.test/r/
  assert_line '    built by the first that works here of: native (ready picks it)'
  yq -i '.steps[0].settings.makes.images.steps.builder = ["native", "dagger"]' "${WS}/.woodpecker/steps-image.yml"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "steps-image.yml: the image steps may be built by dagger, which only an extension checks, and its ready step has no extension: set one, or take dagger off its builder list"
}

@test "builder: ready picks a plugin step of the workflow with nothing to check, after native when native works" {
  # Issue: #48
  stand_in podman 'exit 125'
  stand_in docker 'exit 1'
  plugin '{"makes": {"images": {"lemmy": {"build": "docker/Dockerfile", "builder": ["native", "step:publish_release_docker_amd64"]}}}}'
  assert_success
  assert_line "ready: builder lemmy: step:publish_release_docker_amd64 (a plugin step, which Woodpecker runs after ready), the first of native, step:publish_release_docker_amd64 that works here (native: podman doesn't answer (podman info), docker doesn't answer (docker info)), in .naqsha/settings.json for the steps after ready"
  run jq -c . "${WS}/.naqsha/settings.json"
  assert_output '{"builders":{"lemmy":{"builder":"step:publish_release_docker_amd64"}}}'
  rm -r "${WS}/.naqsha"
  stand_in docker '[[ $1 == info ]]'
  plugin '{"makes": {"images": {"lemmy": {"build": "docker/Dockerfile", "builder": ["native", "step:publish_release_docker_amd64"]}}}}'
  assert_success
  run jq -c . "${WS}/.naqsha/settings.json"
  assert_output '{"builders":{"lemmy":{"builder":"native","program":"docker"}}}'
}

# plugin_builder <builder step's YAML lines>: Lemmy's release workflow, whose image lemmy is built
# by the step publish_release_docker_amd64, given after the ready step.
plugin_builder() {
  mkdir -p "${WS}/docker"
  printf 'FROM rust\n' >"${WS}/docker/Dockerfile"
  workflow release 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Publishes the release image.
      leaves: []
      makes:
        images:
          lemmy: {build: docker/Dockerfile, builder: [step:publish_release_docker_amd64]}
'"$1"
}

@test "builder: lint passes a plugin step of the workflow that builds the image's build file, with no extension; explain shows the plugin" {
  # Issue: #48
  plugin_builder '  - name: publish_release_docker_amd64
    image: woodpeckerci/plugin-docker-buildx
    settings: {repo: dessalines/lemmy, dockerfile: ./docker/Dockerfile, platforms: linux/amd64}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '    built by the first that works here of: step:publish_release_docker_amd64 (ready picks it)'
  assert_line '      step:publish_release_docker_amd64: built by the step publish_release_docker_amd64 (the plugin woodpeckerci/plugin-docker-buildx)'
  # A plugin with no dockerfile setting builds its own default: nothing to hold it to.
  plugin_builder '  - name: publish_release_docker_amd64
    image: woodpeckerci/plugin-docker-buildx
    settings: {repo: dessalines/lemmy}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
}

@test "builder: an extension's names needn't declare a plugin step builder" {
  # Issue: #48
  names_ext
  printf 'FROM x\n' >"${WS}/Dockerfile"
  workflow tools 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the tools.
      leaves: []
      extension: ./ext-names
      makes: {images: {steps: {build: Dockerfile, builder: [dagger, step:build]}}}
  - name: build
    image: woodpeckerci/plugin-docker-buildx
    settings: {dockerfile: Dockerfile}'
  run --separate-stderr "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  assert_equal "${stderr}" ""
}

@test "builder: lint fails on a plugin step builder that isn't there, isn't a plugin step, or builds another file" {
  # Issue: #48
  plugin_builder '  - name: publish_release_docker_arm64
    image: woodpeckerci/plugin-docker-buildx
    settings: {dockerfile: docker/Dockerfile}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "release.yml: the image lemmy may be built by step:publish_release_docker_amd64, which no step after ready is: name one of publish_release_docker_arm64"
  plugin_builder '  - name: publish_release_docker_amd64
    image: docker
    commands: [docker build -f docker/Dockerfile .]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "release.yml: the image lemmy may be built by step:publish_release_docker_amd64, which isn't a plugin step (a plugin step has settings and no commands): name the plugin step that builds it, or take step:publish_release_docker_amd64 off its builder list"
  plugin_builder '  - name: publish_release_docker_amd64
    image: woodpeckerci/plugin-docker-buildx
    settings: {dockerfile: Dockerfile}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "release.yml: the image lemmy is built from docker/Dockerfile, but step publish_release_docker_amd64, its builder, builds Dockerfile (its dockerfile setting): make them the same file"
}

@test "rules: lint checks what keeps each rule is there, explain marks one kept by nothing, paths counts its files" {
  mkdir -p "${WS}/tests"
  printf '@test "no step pushes to main" {\n  true\n}\n' >"${WS}/tests/no-main.bats"
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      rules:
        - {rule: The steps never push to main., by: "tests/no-main.bats: no step pushes to main"}
        - {rule: A log never prints a secret., by: none}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker" --base https://example.test/r/
  assert_line '  rule: The steps never push to main. — kept by [tests/no-main.bats](https://example.test/r/tests/no-main.bats): no step pushes to main'
  assert_line '  rule: A log never prints a secret. — kept by nothing: only said'
  run "${NQ}" paths "${WS}/.woodpecker"
  assert_line 'tests/no-main.bats'
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      rules:
        - {rule: The steps never push to main., by: "tests/no-main.bats: no push at all"}
        - {rule: The cache stays small., by: tests/cache.bats}
        - {rule: Nothing said., by: ""}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "test.yml: a rule of its ready step is kept by tests/no-main.bats: no push at all, but tests/no-main.bats doesn't say no push at all: fix its by to the name it has now"
  assert_line "test.yml: a rule of its ready step is kept by tests/cache.bats, which isn't in the checkout: fix its by, or say by: none"
  assert_line --regexp "^test\.yml: the ready step's settings aren't what the schema allows: "
}

# gate <steps after ready>: a workflow w whose ready step needs nothing, then those steps.
gate() {
  mkdir -p "${WS}/.woodpecker"
  printf 'steps:\n  - name: ready\n    image: naqsha\n    settings: {does: Runs the tests., leaves: []}\n%s\n' "$1" >"${WS}/.woodpecker/w.yml"
}

@test "lint fails on each step that doesn't wait for ready in a workflow with depends_on, an empty one too" {
  gate '  - {name: a, image: bash, commands: [a], depends_on: [ready]}
  - {name: b, image: bash, commands: [b], depends_on: []}
  - {name: c, image: bash, commands: [c]}
  - {name: d, image: bash, commands: [d], depends_on: b}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  refute_output --partial 'step a '
  local s
  for s in b c d; do
    assert_line "w.yml: step ${s} doesn't wait for ready, so it runs even when ready fails (once a step has depends_on, each step waits only for those it names): add ready to its depends_on, or a step that waits for ready"
  done
}

@test "lint passes steps that wait for ready themselves or through others, and steps in order with no depends_on" {
  gate '  - {name: last, image: bash, commands: [l], depends_on: [mid]}
  - {name: mid, image: bash, commands: [m], depends_on: first}
  - {name: first, image: bash, commands: [f], depends_on: [ready]}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  gate '  - {name: a, image: bash, commands: [a]}
  - {name: b, image: bash, commands: [b]}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
}

@test "a list merged into a list (- <<: *list) is read as Woodpecker reads it, in explain, paths and lint" {
  mkdir -p "${WS}/.woodpecker"
  printf 'echo\n' >"${WS}/run.sh"
  cat >"${WS}/.woodpecker/w.yml" <<'EOF'
variables:
  - &env {A: "1"}
  - &docs [docs/**, README.md]
  - &more
    - <<: *docs
    - web/**
  - &setup [./run.sh]
when:
  - event: push
    path:
      include:
        - <<: *more
        - go.mod
steps:
  - name: ready
    image: naqsha
    settings: {does: Runs the tests., leaves: [], trigger: by-hand}
  - name: test
    image: bash
    environment: {<<: *env, B: "2"}
    commands:
      - <<: *setup
      - make test
EOF
  run "${NQ}" explain "${WS}/.woodpecker" --json
  assert_success
  run jq -c '.workflows[0].when[0].paths, .unreadable' <<<"${output}"
  assert_line '["README.md","docs/**","go.mod","web/**"]'
  assert_line '[]'
  run "${NQ}" paths "${WS}/.woodpecker" w
  assert_line run.sh
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
}

@test "explain names a file it can't read, maps the rest and exits 2; lint and paths stop at it" {
  gate '  - {name: a, image: bash, commands: [a]}'
  printf 'steps: [\n' >"${WS}/.woodpecker/bad.yml"
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_failure 2
  assert_line "naqsha: bad.yml isn't YAML yq can read, so it isn't on the map"
  assert_line '  steps: ready, a'
  refute_line --partial 'bad ('
  run bash -c '"$1" explain "$2" --json 2>/dev/null | jq -c "[.unreadable, [.workflows[].workflow]]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_output '[[".woodpecker/bad.yml"],["w"]]'
  local c
  for c in lint paths; do
    run "${NQ}" "${c}" "${WS}/.woodpecker"
    assert_failure 2
    assert_output "naqsha: bad.yml isn't YAML yq can read"
  done
}

@test "explain shows a secret a plugin step gets in its settings, at any depth, beside those in an environment" {
  mkdir -p "${WS}/.woodpecker"
  cat >"${WS}/.woodpecker/w.yml" <<'EOF'
steps:
  - name: ready
    image: naqsha
    settings: {does: Publishes the image., leaves: [], secrets: {P: {from_secret: docker_password}}}
  - name: publish
    image: docker-buildx
    environment: {TOKEN: {from_secret: gh_token}}
    settings:
      repo: acme/app
      username: {from_secret: docker_username}
      logins: [{registry: quay.io, password: {from_secret: quay_token}}]
EOF
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line "  step publish: secret TOKEN, Woodpecker's gh_token"
  assert_line "  step publish: secret in its settings, username, Woodpecker's docker_username"
  assert_line "  step publish: secret in its settings, logins.0.password, Woodpecker's quay_token"
  refute_line --partial 'step ready: secret'
  run bash -c '"$1" explain "$2" --json | jq -c ".workflows[0].step_secrets[]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_line '{"step":"publish","variable":"TOKEN","from_secret":"gh_token"}'
  assert_line '{"step":"publish","setting":"username","from_secret":"docker_username"}'
}

# checked <name> <stage, or ""> <checks, YAML flow> [<programs, YAML flow>]: a workflow whose step
# lint runs those checks, its ready step listing those programs, each with its reason.
checked() {
  local programs=""
  [[ -z ${4:-} ]] || programs="      programs: $4"$'\n'"      why: {programs: $(yq -o=json -I=0 'map_values("a check runs it.")' <<<"$4")}"$'\n'
  mkdir -p "${WS}/.woodpecker"
  printf 'steps:\n  - name: ready\n    image: naqsha\n    settings:\n      does: Lints the change.\n      leaves: []\n%s%s      checks: %s\n  - {name: lint, image: bash, commands: [make lint]}\n' \
    "${2:+      stage: $2$'\n'}" "${programs}" "$3" >"${WS}/.woodpecker/$1.yml"
}

# From an image with a fixed tag, so a program needs no pin.
TOOLS_IMAGE='{from: "image:alpine:3.20"}'

@test "checks: explain shows each, with the tools it runs inside, and --checks is one table by tool and stage" {
  local p="{shellcheck: ${TOOLS_IMAGE}, prek: ${TOOLS_IMAGE}, bazel: ${TOOLS_IMAGE}, markdownlint: ${TOOLS_IMAGE}, codespell: ${TOOLS_IMAGE}}"
  checked pr pull-request '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, via: [prek, bazel], files: changed}, md: {does: Checks a|b., step: lint, tool: markdownlint, files: changed}}' "${p}"
  checked queue merge-queue '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, via: [prek, bazel], files: every, again: the code is joined, options: {mode: quick}, otherwise: the full check}}' "${p}"
  checked extra '' '{spell: {does: Finds typos., step: lint, tool: codespell, files: docs}}' "${p}"
  run "${NQ}" lint "${WS}/.woodpecker" --strict
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '  stage: pull-request'
  assert_line '  check sh: shellcheck (in prek → bazel), files: changed, in step lint — Finds shell mistakes.'
  assert_line "  check sh: shellcheck (in prek → bazel), files: every, in step lint — Finds shell mistakes.; options: {\"mode\":\"quick\"}; when it can't run: the full check; runs again: the code is joined"
  refute_line --partial 'checks sh'
  run "${NQ}" explain "${WS}/.woodpecker" --checks
  assert_success
  local img='from the image alpine:3.20'
  assert_output "| Tool | Check | pull-request | merge-queue | extra | What it finds | Programs |
| --- | --- | --- | --- | --- | --- | --- |
| codespell | spell | – | – | docs | Finds typos. | codespell: ${img} |
| markdownlint | md | changed (pr) | – | – | Checks a\\|b. | markdownlint: ${img} |
| shellcheck (in prek → bazel) | sh | changed (pr) | every (queue) | – | Finds shell mistakes. | shellcheck: ${img}; prek: ${img}; bazel: ${img} |"
  run bash -c '"$1" explain "$2" --checks --json | jq -c ".columns, (.checks[] | [.tool, .workflow, .stage, .files, .again])"' _ "${NQ}" "${WS}/.woodpecker"
  assert_line '["pull-request","merge-queue","extra"]'
  assert_line '["shellcheck","queue","merge-queue","every","the code is joined"]'
}

@test "checks: lint warns when a tool gets overlapping files twice before a merge, and --strict fails on it" {
  local p="{shellcheck: ${TOOLS_IMAGE}}"
  checked pr pull-request '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed}}' "${p}"
  checked queue merge-queue '{scripts: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: every}}' "${p}"
  local said='warning: shellcheck runs twice before a merge on files that overlap: check sh in pr, step lint (files: changed), and check scripts in queue, step lint (files: every): take one off, or say under again why it runs again'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_line "${said}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line "${said}"
  # Not before a merge, or other files: no repeat.
  checked queue nightly '{scripts: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: every}}' "${p}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  checked queue merge-queue '{scripts: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: vendored}}' "${p}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  rm "${WS}/.woodpecker/queue.yml"
  # In one workflow, whatever its stage.
  checked pr '' '{a: {does: Lints., step: lint, tool: pnpm lint, files: every}, b: {does: Lints., step: lint, tool: pnpm lint, files: every}}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line --partial 'warning: pnpm lint runs twice before a merge'
}

@test "checks: lint fails on a step that isn't there and on a check with no tool; the plugin takes checks and stage as the map's" {
  checked pr pull-request '{sh: {does: Finds shell mistakes., step: lnt, tool: shellcheck, files: changed}}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "pr.yml: its ready step's check sh names the step lnt, which no step after ready is: name one of lint"
  checked pr pull-request '{sh: {does: Finds shell mistakes., step: lint, files: changed}}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --partial "pr.yml: the ready step's settings aren't what the schema allows"
  plugin '{"does": "Lints.", "stage": "pull-request", "checks": {"sh": {"does": "Finds mistakes.", "step": "lint", "tool": "shellcheck", "files": "changed"}}}'
  assert_success
  assert_output 'ready: checks: sh, in .naqsha/settings.json for the steps after ready
ready: stage: pull-request, in .naqsha/settings.json for the steps after ready
ready: check sh gets every file (list: null): Woodpecker gave no list of the changed files (CI_PIPELINE_FILES): another event, or too many files
ready: test has all it needs'
}

# bats test_tags=issue:38
@test "checks: a fix is on the map, in explain, in --checks and its JSON, and counts for repeats like any check" {
  local p="{gazelle: ${TOOLS_IMAGE}, bazel: ${TOOLS_IMAGE}, shellcheck: ${TOOLS_IMAGE}}"
  checked pr pull-request '{build: {does: Finds a stale BUILD file., step: lint, tool: gazelle, via: [bazel], files: every, fix: {command: "tools/regen --push", push: true}}, sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed}}' "${p}"
  checked queue merge-queue '{build: {does: Finds a stale BUILD file., step: lint, tool: gazelle, via: [bazel], files: every, again: the code is joined, fix: {command: tools/regen}}}' "${p}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '  check build: gazelle (in bazel), files: every, in step lint — Finds a stale BUILD file.; fixes it with: tools/regen --push, and pushes the fix'
  assert_line '  check build: gazelle (in bazel), files: every, in step lint — Finds a stale BUILD file.; runs again: the code is joined; fixes it with: tools/regen'
  assert_line '  check sh: shellcheck, files: changed, in step lint — Finds shell mistakes.'
  run "${NQ}" explain "${WS}/.woodpecker" --checks
  assert_success
  local img='from the image alpine:3.20'
  assert_output "| Tool | Check | pull-request | merge-queue | What it finds | Programs | Fixes it with |
| --- | --- | --- | --- | --- | --- | --- |
| gazelle (in bazel) | build | every (pr) | every (queue) | Finds a stale BUILD file. | gazelle: ${img}; bazel: ${img} | \`tools/regen --push\`, pushed (pr); \`tools/regen\` (queue) |
| shellcheck | sh | changed (pr) | – | Finds shell mistakes. | shellcheck: ${img} | – |"
  run bash -c '"$1" explain "$2" --checks --json | jq -c ".checks[] | [.check, .workflow, .fix]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_line '["build","pr",{"command":"tools/regen --push","push":true}]'
  assert_line '["build","queue",{"command":"tools/regen","push":false}]'
  assert_line '["sh","pr",null]'
  # A fix doesn't hide a repeat.
  checked queue merge-queue '{build: {does: Finds a stale BUILD file., step: lint, tool: gazelle, files: every, fix: {command: tools/regen}}}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line --partial 'warning: gazelle runs twice before a merge'
}

# bats test_tags=issue:38
@test "checks: lint fails on a fix with no command, or with a key the schema doesn't know; the plugin takes a fix as the map's" {
  local bad
  for bad in '{push: true}' '{command: tools/regen, push: yes-please}' '{command: tools/regen, branch: main}' '{command: " "}'; do
    checked pr pull-request "{build: {does: Finds a stale BUILD file., step: lint, tool: gazelle, files: every, fix: ${bad}}}"
    run "${NQ}" lint "${WS}/.woodpecker"
    assert_failure 1
    assert_line --partial "pr.yml: the ready step's settings aren't what the schema allows"
  done
  plugin '{"does": "Lints.", "checks": {"build": {"does": "Finds a stale BUILD file.", "step": "lint", "tool": "gazelle", "files": "every", "fix": {"command": "tools/regen --push", "push": true}}}}'
  assert_success
  assert_output 'ready: checks: build, in .naqsha/settings.json for the steps after ready
ready: check build gets every file (list: null): its files is every
ready: test has all it needs'
  # The steps are handed the fix as the map says it.
  run jq -c .checks.build.fix "${WS}/.naqsha/settings.json"
  assert_output '{"command":"tools/regen --push","push":true}'
}

# bats test_tags=issue:43
@test "stage: a list puts a check in each of its stages' columns, and explain says each; the plugin takes a list" {
  local p="{shellcheck: ${TOOLS_IMAGE}}"
  checked pr '[pull-request, after-merge]' '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed}}' "${p}"
  checked nightly nightly '{all: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: every}}' "${p}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '  stage: pull-request, after-merge'
  assert_line '  stage: nightly'
  run "${NQ}" explain "${WS}/.woodpecker" --checks
  assert_success
  local img='from the image alpine:3.20'
  assert_output "| Tool | Check | pull-request | after-merge | nightly | What it finds | Programs |
| --- | --- | --- | --- | --- | --- | --- |
| shellcheck | all | – | – | every (nightly) | Finds shell mistakes. | shellcheck: ${img} |
| shellcheck | sh | changed (pr) | changed (pr) | – | Finds shell mistakes. | shellcheck: ${img} |"
  run bash -c '"$1" explain "$2" --checks --json | jq -c ".columns, (.checks[] | [.check, .stage])"' _ "${NQ}" "${WS}/.woodpecker"
  assert_line '["pull-request","after-merge","nightly"]'
  assert_line '["sh",["pull-request","after-merge"]]'
  # A list is of words, each once, and not empty.
  local bad
  for bad in '[]' '[pull-request, pull-request]' '[Pull-Request]'; do
    checked pr "${bad}" '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed}}' "${p}"
    run "${NQ}" lint "${WS}/.woodpecker"
    assert_failure 1
    assert_line --partial "pr.yml: the ready step's settings aren't what the schema allows"
  done
  plugin '{"does": "Lints.", "stage": ["pull-request", "after-merge"]}'
  assert_success
  assert_output 'ready: stage: pull-request, after-merge, in .naqsha/settings.json for the steps after ready
ready: test has all it needs'
}

# bats test_tags=issue:43
@test "stage: the repeat warning counts each stage of a list that is before a merge" {
  local p="{shellcheck: ${TOOLS_IMAGE}}"
  checked pr '[after-merge, pull-request]' '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed}}' "${p}"
  checked queue '[merge-queue, nightly]' '{scripts: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: every}}' "${p}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line 'warning: shellcheck runs twice before a merge on files that overlap: check sh in pr, step lint (files: changed), and check scripts in queue, step lint (files: every): take one off, or say under again why it runs again'
  rm "${WS}/.woodpecker/queue.yml"
  # One check, at both stages before a merge.
  checked pr '[pull-request, merge-queue]' '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed}}' "${p}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line 'warning: shellcheck runs twice before a merge on the same files: check sh in pr, step lint (files: changed), whose stage is both pull-request and merge-queue: take one off its stage, or say under again why it runs again'
  checked pr '[pull-request, merge-queue]' '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed, again: the code is joined}}' "${p}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
}

# bats test_tags=issue:83
@test "check stage: a check with a stage of its own is only in those columns of explain --checks, and explain and --json say it" {
  local p="{rustfmt: ${TOOLS_IMAGE}, shellcheck: ${TOOLS_IMAGE}}"
  checked pr '[pull-request, nightly]' '{fmt: {does: Finds unformatted code., step: lint, tool: rustfmt, files: every, stage: pull-request}, sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: every}}' "${p}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '  check fmt: rustfmt, files: every, in step lint — Finds unformatted code.; only at pull-request'
  assert_line '  check sh: shellcheck, files: every, in step lint — Finds shell mistakes.'
  run "${NQ}" explain "${WS}/.woodpecker" --checks
  assert_success
  local img='from the image alpine:3.20'
  assert_output "| Tool | Check | pull-request | nightly | What it finds | Programs |
| --- | --- | --- | --- | --- | --- |
| rustfmt | fmt | every (pr) | – | Finds unformatted code. | rustfmt: ${img} |
| shellcheck | sh | every (pr) | every (pr) | Finds shell mistakes. | shellcheck: ${img} |"
  run bash -c '"$1" explain "$2" --checks --json | jq -c ".columns, (.checks[] | [.check, .stage, .workflow_stage])"' _ "${NQ}" "${WS}/.woodpecker"
  assert_line '["pull-request","nightly"]'
  assert_line '["fmt","pull-request",["pull-request","nightly"]]'
  assert_line '["sh",["pull-request","nightly"],null]'
}

# bats test_tags=issue:83
@test "check stage: lint fails on a check's stage its workflow doesn't have, and the schema takes a word or a list" {
  checked pr '[pull-request, nightly]' '{fmt: {does: Finds unformatted code., step: lint, tool: rustfmt, files: every, stage: [nightly, merge-queue]}}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "pr.yml: its ready step's check fmt runs at the stage merge-queue, which isn't one of its workflow's (its stage says pull-request, nightly): add merge-queue to the workflow's stage, or take it off the check's"
  refute_line --partial 'runs at the stage nightly'
  checked pr '' '{fmt: {does: Finds unformatted code., step: lint, tool: rustfmt, files: every, stage: nightly}}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "pr.yml: its ready step's check fmt runs at the stage nightly, which isn't one of its workflow's (its ready step says no stage): add nightly to the workflow's stage, or take it off the check's"
  local bad
  for bad in '[]' '[nightly, nightly]' 'Nightly'; do
    checked pr nightly "{fmt: {does: Finds unformatted code., step: lint, tool: rustfmt, files: every, stage: ${bad}}}"
    run "${NQ}" lint "${WS}/.woodpecker"
    assert_failure 1
    assert_line --partial "pr.yml: the ready step's settings aren't what the schema allows"
  done
}

# bats test_tags=issue:83
@test "check stage: the repeat warning counts a check only at its own stages" {
  local p="{shellcheck: ${TOOLS_IMAGE}}"
  # One check on pull requests, one only each night: no repeat before a merge.
  checked pr '[pull-request, nightly]' '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed, stage: pull-request}, all: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: every, stage: nightly}}' "${p}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  # The same two at the workflow's stages repeat.
  checked pr '[pull-request, nightly]' '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed}, all: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: every}}' "${p}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line --partial 'warning: shellcheck runs twice before a merge on files that overlap'
  # A check of a workflow at pull-request and merge-queue that runs only at one of them doesn't repeat itself.
  checked pr '[pull-request, merge-queue]' '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed, stage: merge-queue}}' "${p}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  # And one in another workflow is counted at its own stage only.
  checked pr '[pull-request, nightly]' '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed, stage: nightly}}' "${p}"
  checked queue merge-queue '{all: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: every}}' "${p}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
}

# reused <reuses>: the workflows made_things writes, and one, lint, whose check unit reuses that.
reused() {
  made_things
  checked lint '' "{unit: {does: Runs the unit tests., step: lint, tool: go test, files: reached, reuses: $1}}"
}

# bats test_tags=issue:83
@test "check reuses: lint passes a cache a workflow makes, or none, and fails on a name that is no cache" {
  reused php-deps
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  reused none
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  reused test-results
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "lint.yml: its ready step's check unit reuses test-results, which is no cache a workflow makes (makes.caches), no name its ready step takes: name the cache its results come from, or none for a check that always runs"
  reused 'Not A Name'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --partial "lint.yml: the ready step's settings aren't what the schema allows"
}

# bats test_tags=issue:83
@test "check reuses: explain says it on the check's line, --checks in its cell, --json carries it" {
  made_things
  checked lint '' '{unit: {does: Runs the unit tests., step: lint, tool: go test, files: reached, reuses: php-deps}, live: {does: Calls the real service., step: lint, tool: go test, files: every, reuses: none}}'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line "  check unit: go test, files: reached, in step lint — Runs the unit tests.; reuses its results from the cache php-deps when what it reads didn't change"
  assert_line '  check live: go test, files: every, in step lint — Calls the real service.; always runs, reusing no results'
  run "${NQ}" explain "${WS}/.woodpecker" --checks
  assert_success
  assert_line --partial '| go test | live | every (always runs) | Calls the real service. |'
  assert_line --partial '| go test | unit | reached (reuses php-deps) | Runs the unit tests. |'
  run bash -c '"$1" explain "$2" --checks --json | jq -c ".checks[] | [.check, .reuses]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_line '["live","none"]'
  assert_line '["unit","php-deps"]'
}

# staged <name> <stage> <when, YAML flow>: a workflow at that stage that runs on that when.
staged() {
  mkdir -p "${WS}/.woodpecker"
  printf 'when: %s\nsteps:\n  - name: ready\n    image: naqsha\n    settings:\n      does: Lints the change.\n      leaves: []\n      stage: %s\n  - {name: lint, image: bash, commands: [make lint]}\n' \
    "$3" "$2" >"${WS}/.woodpecker/$1.yml"
}

# bats test_tags=issue:43
@test "stage: lint warns when a workflow's when has an event no stage covers, or a stage no event covers" {
  staged w nightly '[{event: pull_request}, {event: cron, cron: nightly}]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_output "w.yml: warning: its when runs it on pull_request, which is at pull-request or merge-queue, but its stage says nightly: add pull-request to its stage, or take that event off its when
naqsha lint: 1 ready steps, all as the schema says"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  staged w '[pull-request, nightly]' '[{event: pull_request}, {event: cron, cron: nightly}]'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  staged w '[pull-request, after-merge]' '{event: pull_request}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_line "w.yml: warning: its stage says after-merge, but no event in its when runs it there (a push to the default branch): add that event to its when, or take after-merge off its stage"
  staged w '[pull-request, after-merge]' '{event: [pull_request, push], branch: main}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  staged w pull-request '{event: push, branch: "${CI_REPO_DEFAULT_BRANCH}"}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_line "w.yml: warning: its when runs it on push to \${CI_REPO_DEFAULT_BRANCH}, which is at after-merge, but its stage says pull-request: add after-merge to its stage, or take that event off its when"
  assert_line "w.yml: warning: its stage says pull-request, but no event in its when runs it there (a pull_request): add that event to its when, or take pull-request off its stage"
  # A merge queue's pull request, by its evaluate, or a push to its branch.
  staged w merge-queue '{event: pull_request, evaluate: "CI_COMMIT_SOURCE_BRANCH startsWith \"mergify/merge-queue/\""}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  staged w merge-queue '{event: push, branch: "gh-readonly-queue/*"}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  staged w merge-queue '{event: pull_request, evaluate: "not (CI_COMMIT_SOURCE_BRANCH startsWith \"mergify/merge-queue/\")"}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_line 'w.yml: warning: its when runs it on pull_request not from a merge-queue branch, which is at pull-request, but its stage says merge-queue: add pull-request to its stage, or take that event off its when'
  assert_line 'w.yml: warning: its stage says merge-queue, but no event in its when runs it there (a pull_request from, or a push to, a merge-queue branch): add that event to its when, or take merge-queue off its stage'
  staged w nightly '{event: [cron, tag]}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
}

# bats test_tags=issue:43
@test "stage: lint doesn't warn where it can't tell: other events, the project's own words, a when it can't read" {
  local when
  # tag, manual and deployment are at no stage; a stage word of the project's own covers what it may.
  for when in '{event: [tag, manual, deployment]}' '{event: [pull_request, cron]}'; do
    staged w '[release]' "${when}"
    run "${NQ}" lint --strict "${WS}/.woodpecker"
    assert_success
  done
  staged w '[nightly, weekly]' '[{event: cron}, {event: pull_request}]'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  # No event, an evaluate that says more, or a push to any or another branch.
  for when in '{branch: main}' '{event: pull_request, evaluate: "CI_COMMIT_AUTHOR == \"bot\""}' \
    '{event: push}' '{event: push, branch: "release/*"}' '{event: cron, evaluate: "CI_COMMIT_BRANCH == \"main\" && CI_PIPELINE_CRON == \"x\""}'; do
    staged w after-merge "${when}"
    run "${NQ}" lint --strict "${WS}/.woodpecker"
    assert_success
  done
}

# whenned <checks, YAML flow> <the lint step's when, or ""> [<the workflow's when>]: a workflow, w,
# at pull-request, whose step lint runs those checks with the programs from an image.
whenned() {
  mkdir -p "${WS}/.woodpecker"
  printf '%ssteps:\n  - name: ready\n    image: naqsha\n    settings:\n      does: Lints the change.\n      leaves: []\n      stage: pull-request\n      programs: {shellcheck: %s}\n      why: {programs: {shellcheck: a check runs it.}}\n      checks: %s\n  - {name: lint, image: bash, commands: [make lint]%s}\n' \
    "${3:+when: $3$'\n'}" "${TOOLS_IMAGE}" "$1" "${2:+, when: $2}" >"${WS}/.woodpecker/w.yml"
}

# bats test_tags=issue:44
@test "check when: the schema takes paths, label, title, cron and every-files-when, and nothing else; the plugin takes it" {
  local c='does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed'
  whenned "{sh: {${c}, when: {paths: [src/**], label: feature, title: release, cron: nightly, every-files-when: [tests/lint/**]}}}" \
    '{path: {include: [src/**]}, evaluate: "CI_COMMIT_PULL_REQUEST_LABELS contains \"feature\""}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  local bad
  for bad in '{}' '{branch: main}' '{paths: src/**}' '{paths: []}' '{label: [feature]}' '{every-files-when: tests/run}' '{title: " "}'; do
    whenned "{sh: {${c}, when: ${bad}}}" ''
    run "${NQ}" lint "${WS}/.woodpecker"
    assert_failure 1
    assert_line --partial "w.yml: the ready step's settings aren't what the schema allows"
  done
  plugin '{"does": "Lints.", "checks": {"sh": {"does": "Finds mistakes.", "step": "lint", "tool": "shellcheck", "files": "changed", "when": {"label": "feature", "every-files-when": ["tests/run"]}}}}'
  assert_success
  assert_output 'ready: checks: sh, in .naqsha/settings.json for the steps after ready
ready: check sh gets every file (list: null): Woodpecker gave no list of the changed files (CI_PIPELINE_FILES): another event, or too many files
ready: test has all it needs'
}

# bats test_tags=issue:85
@test "list: a files: changed check gets the changed paths that are in the checkout, and an empty list when none changed" {
  printf 'echo a\n' >"${WS}/a.sh"
  mkdir -p "${WS}/lib"
  printf 'echo b\n' >"${WS}/lib/b.sh"
  CI_PIPELINE_FILES='["a.sh", "gone.sh", "lib/b.sh"]' plugin '{"does": "Lints.", "checks": {"sh": {"does": "Finds mistakes.", "step": "lint", "tool": "shellcheck", "files": "changed"}}}'
  assert_success
  assert_line 'ready: check sh gets 2 of the changed files that are in the checkout (list)'
  # gone.sh was deleted by the change: it isn't handed over.
  run jq -c '.checks.sh.list' "${WS}/.naqsha/settings.json"
  assert_output '["a.sh","lib/b.sh"]'
  run jq -r '.checks.sh.list // empty | .[]' "${WS}/.naqsha/settings.json"
  assert_output 'a.sh
lib/b.sh'
  rm -rf "${WS}/.naqsha"
  CI_PIPELINE_FILES='[]' plugin '{"does": "Lints.", "checks": {"sh": {"does": "Finds mistakes.", "step": "lint", "tool": "shellcheck", "files": "changed"}}}'
  assert_success
  assert_line 'ready: check sh gets 0 of the changed files that are in the checkout (list)'
  run jq -c '.checks.sh.list' "${WS}/.naqsha/settings.json"
  assert_output '[]'
}

# bats test_tags=issue:85
@test "list: null for files: every, with no list from Woodpecker, and when an every-files-when glob matches, and the log says which" {
  local checks='{"sh": {"does": "Finds mistakes.", "step": "lint", "tool": "shellcheck", "files": "changed", "when": {"every-files-when": ["tests/lint/**", "tests/run"]}},
    "all": {"does": "Finds mistakes.", "step": "lint", "tool": "markdownlint", "files": "every"}}'
  mkdir -p "${WS}/tests/lint"
  printf 'x\n' >"${WS}/a.sh"
  printf 'x\n' >"${WS}/tests/lint/rules.sh"
  plugin "{\"does\": \"Lints.\", \"checks\": ${checks}}"
  assert_success
  assert_line 'ready: check sh gets every file (list: null): Woodpecker gave no list of the changed files (CI_PIPELINE_FILES): another event, or too many files'
  assert_line 'ready: check all gets every file (list: null): its files is every'
  run jq -c '(.checks.sh | [has("list"), .list]), (.checks.all | [has("list"), .list])' "${WS}/.naqsha/settings.json"
  assert_output '[true,null]
[true,null]'
  rm -rf "${WS}/.naqsha"
  CI_PIPELINE_FILES='["a.sh", "tests/lint/rules.sh"]' plugin "{\"does\": \"Lints.\", \"checks\": ${checks}}"
  assert_success
  assert_line 'ready: check sh gets every file (list: null): tests/lint/rules.sh changed, which its every-files-when tests/lint/** matches'
  run jq -c '.checks.sh | [has("list"), .list]' "${WS}/.naqsha/settings.json"
  assert_output '[true,null]'
  # A change that touches none of the globs gets its list.
  rm -rf "${WS}/.naqsha"
  CI_PIPELINE_FILES='["a.sh"]' plugin "{\"does\": \"Lints.\", \"checks\": ${checks}}"
  assert_success
  run jq -c '.checks.sh.list' "${WS}/.naqsha/settings.json"
  assert_output '["a.sh"]'
}

# bats test_tags=issue:85
@test "list: a check whose files is another word, such as reached, gets no list" {
  printf 'x\n' >"${WS}/a.sh"
  CI_PIPELINE_FILES='["a.sh"]' plugin '{"does": "Tests.", "checks": {"unit": {"does": "Runs the tests.", "step": "lint", "tool": "bazel test", "files": "reached"}, "mine": {"does": "Finds mistakes.", "step": "lint", "tool": "shellcheck", "files": "scripts"}}}'
  assert_success
  refute_line --partial 'ready: check unit'
  refute_line --partial 'ready: check mine'
  run jq -c '[.checks.unit, .checks.mine | has("list")]' "${WS}/.naqsha/settings.json"
  assert_output '[false,false]'
}

# bats test_tags=issue:44
@test "check when: explain says each check's condition, --checks puts it in its cell, --json carries it" {
  whenned '{docs: {does: Finds a feature with no docs., step: lint, tool: shellcheck, files: changed, when: {label: feature, paths: [docs/**]}}, sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed, when: {title: release, cron: nightly, every-files-when: [tests/lint/**, tests/run]}}, all: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: every, again: the nightly run}}' \
    '{path: [docs/**], evaluate: "CI_COMMIT_PULL_REQUEST_LABELS contains \"feature\""}'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '  check docs: shellcheck, files: changed, in step lint — Finds a feature with no docs.; only when one of these changes: docs/**; only on a pull request labelled feature'
  assert_line '  check sh: shellcheck, files: changed, in step lint — Finds shell mistakes.; only on a pull request whose title has release; only on the cron nightly; every file when one of these changes: tests/lint/**, tests/run'
  assert_line '  check all: shellcheck, files: every, in step lint — Finds shell mistakes.; runs again: the nightly run'
  run "${NQ}" explain "${WS}/.woodpecker" --checks
  assert_success
  assert_output "| Tool | Check | pull-request | What it finds | Programs |
| --- | --- | --- | --- | --- |
| shellcheck | all | every (w) | Finds shell mistakes. | shellcheck: from the image alpine:3.20 |
| shellcheck | docs | changed (w; only when one of these changes: docs/**; only on a pull request labelled feature) | Finds a feature with no docs. | shellcheck: from the image alpine:3.20 |
| shellcheck | sh | changed (w; only on a pull request whose title has release; only on the cron nightly; every file when one of these changes: tests/lint/**, tests/run) | Finds shell mistakes. | shellcheck: from the image alpine:3.20 |"
  run bash -c '"$1" explain "$2" --checks --json | jq -c ".checks[] | [.check, .when]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_line '["all",null]'
  assert_line '["docs",{"label":"feature","paths":["docs/**"]}]'
  assert_line '["sh",{"title":"release","cron":"nightly","every-files-when":["tests/lint/**","tests/run"]}]'
  # A workflow with no stage: the condition alone in the cell.
  checked pr '' '{docs: {does: Finds a feature with no docs., step: lint, tool: shellcheck, files: changed, when: {cron: weekly}}}'
  rm "${WS}/.woodpecker/w.yml"
  run "${NQ}" explain "${WS}/.woodpecker" --checks
  assert_line '| shellcheck | docs | changed (only on the cron weekly) | Finds a feature with no docs. |'
}

# bats test_tags=issue:44
@test "check when: lint warns when a check's paths or label isn't in its step's when or the workflow's, and --strict fails on it" {
  local c='does: Finds a feature with no docs., step: lint, tool: shellcheck, files: changed'
  local paths="w.yml: warning: its ready step's check docs runs only when one of docs/**, api/** changes, but neither step lint's when nor the workflow's has a path.include within those paths: give step lint a when with path.include docs/**, api/**"
  local label="w.yml: warning: its ready step's check docs runs only on a pull request labelled feature, but neither step lint's when nor the workflow's says so: give step lint a when with evaluate: 'CI_COMMIT_PULL_REQUEST_LABELS contains \"feature\"'"
  whenned "{docs: {${c}, when: {paths: [docs/**, api/**], label: feature}}}" ''
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_line "${paths}"
  assert_line "${label}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  # Another label, or a path beyond the check's: still warned of.
  whenned "{docs: {${c}, when: {paths: [docs/**, api/**], label: feature}}}" \
    "{event: pull_request, path: {include: [docs/**, src/**]}, evaluate: 'CI_COMMIT_PULL_REQUEST_LABELS contains \"breaking\"'}"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_line "${paths}"
  assert_line "${label}"
  # The step's own when says both.
  whenned "{docs: {${c}, when: {paths: [docs/**, api/**], label: feature}}}" \
    "[{event: pull_request, path: {include: [docs/**]}, evaluate: 'CI_COMMIT_PULL_REQUEST_LABELS contains \"feature\"'}]"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  # The workflow's when says both (its hand-written path.include is warned of on its own).
  whenned "{docs: {${c}, when: {paths: [docs/**, api/**], label: feature}}}" '' \
    "{event: pull_request, path: [api/**, docs/**], evaluate: \"CI_COMMIT_PULL_REQUEST_LABELS contains 'feature'\"}"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  refute_line --partial "check docs runs only"
}

# bats test_tags=issue:44
@test "check when: lint doesn't warn where it can't read the when clearly, nor on title, cron or every-files-when" {
  local c='does: Finds a feature with no docs., step: lint, tool: shellcheck, files: changed'
  # The labels in another form, or the files in an evaluate.
  whenned "{docs: {${c}, when: {label: feature}}}" "{evaluate: '\"feature\" in CI_COMMIT_PULL_REQUEST_LABELS'}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  whenned "{docs: {${c}, when: {label: feature}}}" "{evaluate: 'CI_COMMIT_PULL_REQUEST_LABELS contains \"feature\" && CI_PIPELINE_EVENT == \"pull_request\"'}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  whenned "{docs: {${c}, when: {paths: [docs/**]}}}" "{evaluate: 'len(CI_PIPELINE_FILES) > 0'}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  # A when that isn't a map.
  whenned "{docs: {${c}, when: {paths: [docs/**]}}}" '[nonsense]'
  run "${NQ}" lint "${WS}/.woodpecker"
  refute_line --partial "runs only when one of"
  # Said on the map only.
  whenned "{docs: {${c}, when: {title: release, cron: nightly, every-files-when: [tests/run]}}}" ''
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
}

# bats test_tags=issue:44
@test "check when: two checks on other labels, titles or crons aren't a repeat; any other when still is" {
  local c='does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed'
  local w="[{event: pull_request, evaluate: 'CI_COMMIT_PULL_REQUEST_LABELS contains \"a\"'}, {event: pull_request, evaluate: 'CI_COMMIT_PULL_REQUEST_LABELS contains \"b\"'}]"
  whenned "{a: {${c}, when: {label: a}}, b: {${c}, when: {label: b}}}" "${w}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  whenned "{a: {${c}, when: {title: x}}, b: {${c}, when: {title: y}}}" ''
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  # The same label, a label and none, or other paths: they may both run on one change.
  local said='warning: shellcheck runs twice before a merge on files that overlap: check a in w, step lint (files: changed), and check b in w, step lint (files: changed): take one off, or say under again why it runs again'
  whenned "{a: {${c}, when: {label: a}}, b: {${c}, when: {label: a}}}" "${w}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line "${said}"
  whenned "{a: {${c}, when: {label: a}}, b: {${c}}}" "${w}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line "${said}"
  whenned "{a: {${c}, when: {title: x}}, b: {${c}, when: {cron: y}}}" ''
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line "${said}"
}

@test "explain --checks says so when no ready step lists checks" {
  gate '  - {name: a, image: bash, commands: [a]}'
  run "${NQ}" explain "${WS}/.woodpecker" --checks
  assert_success
  assert_output 'No ready step says which checks its steps run (checks).'
}

# RAN_CHECKS: a workflow's checks, as JSON: two that step lint runs, and one that step test runs.
RAN_CHECKS='{"sh": {"does": "Finds shell mistakes.", "step": "lint", "tool": "shellcheck", "files": "changed"},
  "md": {"does": "Checks Markdown.", "step": "lint", "tool": "markdownlint", "files": "changed"},
  "unit": {"does": "Runs the unit tests.", "step": "test", "tool": "bats", "files": "every"}}'

# report [<line>...]: the steps' report of the checks they ran, a line each, at REPORT; \t in a
# line is a tab. With no line, a report that says nothing.
report() {
  REPORT="${WS}/.naqsha/ran.tsv"
  mkdir -p "${WS}/.naqsha"
  : >"${REPORT}"
  [[ $# -eq 0 ]] || printf '%b\n' "$@" >"${REPORT}"
}

# bats test_tags=issue:37
@test "checks: ready hands the checks and the stage to the steps in the settings file, beside the limits" {
  plugin '{"does": "Lints.", "stage": ["pull-request", "merge-queue"], "limits": {"time": "1m"},
    "checks": {"sh": {"does": "Finds mistakes.", "step": "lint", "tool": "shellcheck", "via": ["prek"], "files": "changed", "options": {"mode": "full"}},
      "md": {"does": "Checks Markdown.", "step": "lint", "tool": "markdownlint", "files": "changed"}}}'
  assert_success
  assert_line 'ready: checks: md, sh, in .naqsha/settings.json for the steps after ready'
  assert_line 'ready: stage: pull-request, merge-queue, in .naqsha/settings.json for the steps after ready'
  run jq -c '[.limits, .stage, (.checks | keys), .checks.sh]' "${WS}/.naqsha/settings.json"
  assert_output '[{"time":60},["pull-request","merge-queue"],["md","sh"],{"does":"Finds mistakes.","step":"lint","tool":"shellcheck","via":["prek"],"files":"changed","options":{"mode":"full"},"list":null}]'
}

# bats test_tags=issue:37
@test "checks: a stage of one word is handed over as a list, in the file the settings' to names; a workflow with neither is handed no file" {
  printf '%s' '{"repo": "o/r"}' >"${WS}/config.json"
  plugin '{"does": "Lints.", "stage": "nightly", "settings": {"file": "config.json", "keys": ["repo"], "to": "out/run.json"}}'
  assert_success
  assert_line 'ready: stage: nightly, in out/run.json for the steps after ready'
  refute_line --partial 'ready: checks:'
  run jq -c . "${WS}/out/run.json"
  assert_output '{"repo":"o/r","stage":["nightly"]}'
  unset PLUGIN_STAGE PLUGIN_SETTINGS
  plugin '{"does": "Lints.", "configs": {"bazel": ".bazelrc"}}'
  assert_success
  refute_line --partial 'ready: stage:'
  assert [ ! -e "${WS}/.naqsha/settings.json" ]
}

# bats test_tags=issue:37
@test "ran: passes when each check the steps were handed ran, or was said to be skipped with why" {
  plugin "{\"does\": \"Lints.\", \"checks\": ${RAN_CHECKS}}"
  assert_success
  report 'ran\tsh\t12 scripts' 'skipped\tmd\tno Markdown file changed' '' 'ran\tunit'
  run "${NQ}" ran "${REPORT}"
  assert_success
  assert_output "naqsha ran: md was skipped: no Markdown file changed
naqsha ran: sh ran on 12 scripts
naqsha ran: unit ran
naqsha ran: what ran is what the map says: 2 ran, 1 skipped (${REPORT} against the checks in .naqsha/settings.json)"
}

# bats test_tags=issue:37
@test "ran: exits 1 on a check that ran and isn't on the map, and on one on the map that neither ran nor was said to be skipped, naming each" {
  plugin "{\"does\": \"Lints.\", \"checks\": ${RAN_CHECKS}}"
  assert_success
  report 'ran\tsh' 'ran\tgitleaks' 'skipped\told\tits tool is gone'
  run "${NQ}" ran "${REPORT}"
  assert_failure 1
  assert_line 'naqsha ran: sh ran'
  assert_line "naqsha ran: gitleaks ran and isn't on the map: add it to the ready step's checks, or stop running it"
  assert_line "naqsha ran: md is on the map, but neither ran nor was said to be skipped: run it, say it was skipped and why, or take it off the ready step's checks"
  assert_line "naqsha ran: unit is on the map, but neither ran nor was said to be skipped: run it, say it was skipped and why, or take it off the ready step's checks"
  assert_line "naqsha ran: what ran isn't what the map says: 3 to fix (${REPORT} against the checks in .naqsha/settings.json)"
  # One said to be skipped that isn't on the map is only noted.
  assert_line "naqsha ran: note: old was said to be skipped, and isn't on the map"
  # A skip with no reason says nothing.
  report 'ran\tsh' 'skipped\tmd' 'skipped\tunit\t '
  run "${NQ}" ran "${REPORT}"
  assert_failure 1
  assert_line 'naqsha ran: md is on the map, and was said to be skipped with no reason: say why, after its name and a tab'
  assert_line 'naqsha ran: unit is on the map, and was said to be skipped with no reason: say why, after its name and a tab'
  assert_line --partial "naqsha ran: what ran isn't what the map says: 2 to fix"
  # A report that isn't there says nothing ran.
  run "${NQ}" ran "${WS}/none.tsv"
  assert_failure 1
  assert_line "naqsha ran: note: no report at ${WS}/none.tsv, so nothing says a check ran"
  assert_line --partial "naqsha ran: sh is on the map, but neither ran nor was said to be skipped"
  assert_line --partial "naqsha ran: what ran isn't what the map says: 3 to fix"
}

# bats test_tags=issue:37
@test "ran: with --step, only that step's checks count, and one the map gives another step differs" {
  plugin "{\"does\": \"Lints.\", \"checks\": ${RAN_CHECKS}}"
  assert_success
  report 'ran\tsh' 'ran\tmd'
  run "${NQ}" ran "${REPORT}" --step lint
  assert_success
  assert_output "naqsha ran: md ran
naqsha ran: sh ran
naqsha ran: what ran is what the map says: 2 ran, 0 skipped (${REPORT} against step lint's checks in .naqsha/settings.json)"
  report 'ran\tsh' 'ran\tmd' 'ran\tunit' 'ran\tspell'
  run "${NQ}" ran "${REPORT}" --step lint
  assert_failure 1
  assert_line 'naqsha ran: unit ran, and the map says step test runs it, not step lint: make lint its step on the map, or stop running it here'
  assert_line "naqsha ran: spell ran and isn't on the map: add it to the ready step's checks, or stop running it"
  report
  run "${NQ}" ran --step test "${REPORT}"
  assert_failure 1
  assert_output "naqsha ran: unit is one of step test's checks on the map, but neither ran nor was said to be skipped: run it, say it was skipped and why, or take it off the ready step's checks
naqsha ran: what ran isn't what the map says: 1 to fix (${REPORT} against step test's checks in .naqsha/settings.json)"
}

# bats test_tags=issue:37
@test "ran: the checks are the ones in the settings file ready wrote: the one --settings names, none with no file, and nothing is compared when skip is true" {
  printf '%s' '{"repo": "o/r"}' >"${WS}/config.json"
  plugin "{\"does\": \"Lints.\", \"settings\": {\"file\": \"config.json\", \"keys\": [\"repo\"], \"to\": \"out/run.json\"}, \"checks\": ${RAN_CHECKS}}"
  assert_success
  report 'ran\tsh' 'ran\tmd' 'ran\tunit'
  run "${NQ}" ran "${REPORT}" --settings "${WS}/out/run.json"
  assert_success
  assert_line "naqsha ran: what ran is what the map says: 3 ran, 0 skipped (${REPORT} against the checks in ${WS}/out/run.json)"
  # With no settings file, ready handed over no checks, so each one that ran isn't on the map.
  run "${NQ}" ran "${REPORT}"
  assert_failure 1
  assert_line 'naqsha ran: note: no settings file at .naqsha/settings.json: the ready step handed over no checks'
  assert_line "naqsha ran: sh ran and isn't on the map: add it to the ready step's checks, or stop running it"
  # A workflow whose condition (only) doesn't hold is handed skip and no checks: its steps pass
  # without their work, and nothing is compared.
  names_ext
  export FAKE_ONLY=not
  unset PLUGIN_SETTINGS
  plugin "{\"does\": \"Lints.\", \"extension\": \"./ext-names\", \"only\": \"main-changed\", \"checks\": ${RAN_CHECKS}}"
  assert_success
  run jq -c . "${WS}/.naqsha/settings.json"
  assert_output '{"skip":true}'
  report
  run "${NQ}" ran "${REPORT}"
  assert_success
  assert_output "naqsha ran: skip is true in .naqsha/settings.json: the workflow's steps pass without their work, so nothing is compared"
  # A settings file that isn't a JSON object can't be read.
  printf 'no' >"${WS}/.naqsha/settings.json"
  run "${NQ}" ran "${REPORT}"
  assert_failure 2
  assert_output "naqsha: .naqsha/settings.json, the settings file, isn't a JSON object"
}

# bats test_tags=issue:37
@test "ran: with --workflow, the checks are the ones that workflow's file says, with no settings file" {
  checked pr pull-request '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed}, md: {does: Checks Markdown., step: lint, tool: markdownlint, files: changed}}'
  report 'ran\tsh' 'skipped\tmd\tno Markdown file changed'
  run "${NQ}" ran "${REPORT}" "${WS}/.woodpecker" --workflow pr
  assert_success
  assert_line "naqsha ran: what ran is what the map says: 1 ran, 1 skipped (${REPORT} against the checks in ${WS}/.woodpecker/pr.yml)"
  report 'ran\tsh' 'ran\tmd' 'ran\tspell'
  run "${NQ}" ran "${REPORT}" "${WS}/.woodpecker" --workflow pr.yml --step lint
  assert_failure 1
  assert_line "naqsha ran: spell ran and isn't on the map: add it to the ready step's checks, or stop running it"
  assert_line "naqsha ran: what ran isn't what the map says: 1 to fix (${REPORT} against step lint's checks in ${WS}/.woodpecker/pr.yml)"
  run "${NQ}" ran "${REPORT}" "${WS}/.woodpecker" --workflow nightly
  assert_failure 2
  assert_output "naqsha: no workflow nightly in ${WS}/.woodpecker"
}

# bats test_tags=issue:37
@test "ran: a report line that isn't ran or skipped with a check's name isn't read, nor is a call with no report or with two places for the checks" {
  plugin "{\"does\": \"Lints.\", \"checks\": ${RAN_CHECKS}}"
  assert_success
  report 'ran\tsh' 'done\tmd' 'ran'
  run "${NQ}" ran "${REPORT}"
  assert_failure 2
  assert_output "naqsha: ${REPORT}: line 2 isn't ran or skipped, then a tab and a check's name: done md
naqsha: ${REPORT}: line 3 isn't ran or skipped, then a tab and a check's name: ran"
  run "${NQ}" ran
  assert_failure 2
  assert_line '  naqsha ran <file> [--step <name>] [--settings <file>] [--workflow <name> [<dir>]]'
  # The usage ends with the last command.
  assert_line "                    (Markdown, for the repo's AGENTS.md or CLAUDE.md)"
  run "${NQ}" ran "${REPORT}" --settings "${WS}/.naqsha/settings.json" --workflow pr
  assert_failure 2
  run "${NQ}" ran "${REPORT}" "${WS}/.woodpecker"
  assert_failure 2
}

# programmed <programs> [<more settings>]: a workflow, tools, whose ready step lists those programs
# (a YAML flow map), each with its reason, beside the steps image a workflow makes (image).
programmed() {
  image
  printf 'steps:\n  - name: ready\n    image: naqsha\n    settings:\n      does: Lints the change.\n      leaves: []\n%b      programs: %s\n      why: {programs: %s%s}\n  - {name: lint, image: bash, commands: [make lint]}\n' \
    "${2:-}" "$1" "$(yq -o=json -I=0 'map_values("a step runs it.")' <<<"$1")" "${3:-}" >"${WS}/.woodpecker/tools.yml"
}

# bats test_tags=issue:41
@test "programs: ready checks a program from a URL answers, else its fallback, says which it used, and fails when neither does" {
  answers 'https://get.example.test/*' 200
  answers 'https://mirror.example.test/*' 200
  plugin '{"programs": {"bazel": {"from": "https://get.example.test/bazel", "pin": ".bazelrc", "fallback": "https://mirror.example.test/bazel"},
    "jq": {"from": "image:steps"}, "lint-hooks": {"from": "checkout"}, "shellcheck": {"from": "bazel", "pin": ".bazelrc"}}}'
  assert_success
  assert_line 'ready: program bazel: https://get.example.test/bazel answers'
  refute_line --partial 'program jq'
  refute_line --partial 'program shellcheck'
  assert_line 'ready: test has all it needs'
  : >"${FAKE_CURL_RULES}"
  answers 'https://mirror.example.test/*' 200
  plugin '{"programs": {"bazel": {"from": "https://get.example.test/bazel", "pin": ".bazelrc", "fallback": "https://mirror.example.test/bazel"}}}'
  assert_success
  assert_line "ready: program bazel: its fallback, https://mirror.example.test/bazel, stood in: https://get.example.test/bazel doesn't answer (HTTP 000)"
  : >"${FAKE_CURL_RULES}"
  answers 'https://mirror.example.test/*' 503
  plugin '{"programs": {"bazel": {"from": "https://get.example.test/bazel", "pin": ".bazelrc", "fallback": "https://mirror.example.test/bazel"},
    "go": {"from": "https://go.example.test/dl"}}}'
  assert_failure 1
  assert_line "ready: MISSING program bazel: neither https://get.example.test/bazel (HTTP 000) nor its fallback, https://mirror.example.test/bazel (HTTP 503), answers. To fix it: Check this machine's network, and that one of them still serves it, then run the pipeline again."
  assert_line --regexp "^ready: MISSING program go: https://go\.example\.test/dl doesn't answer \(HTTP 000\)\. To fix it: "
  assert_line "ready: test doesn't run: 2 of its needs missing: program bazel; program go"
  unset PLUGIN_PROGRAMS
  plugin '{"hints": {"programs": {"go": {"from": "https://go.example.test/dl"}}}}'
  assert_success
  assert_line --regexp "^ready: note: program go: .*the steps run without it$"
}

# bats test_tags=issue:41
@test "programs: lint fails on a from that is no program on the list, a pin not in the checkout, a program the image doesn't hold" {
  programmed '{jq: {from: "image:steps"}, bazel: {from: "image:steps", pin: .bazelversion}, shellcheck: {from: bazel, pin: tools.lock}, addlicense: {from: go, pin: .bazelversion}, uv: {from: "image:steps", pin: .bazelversion}}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "tools.yml: its ready step's program addlicense comes from go, which isn't a program on its list: add go to programs, or fix the program's from"
  assert_line "tools.yml: its ready step's program shellcheck is pinned in tools.lock, which isn't in the checkout: fix its pin, or add the file"
  assert_line "tools.yml: its ready step's program uv comes from the image steps, whose holds (makes.images.steps in steps-image.yml) doesn't list uv: add it there, or fix the program's from"
  refute_line --partial 'program jq'
  refute_line --partial 'program bazel '
  # A program under hints is on the list too.
  printf '1\n' >"${WS}/tools.lock"
  programmed '{jq: {from: "image:steps"}, shellcheck: {from: bazel, pin: tools.lock}, addlicense: {from: go, pin: tools.lock}}' \
    '      hints: {programs: {bazel: {from: "image:steps", pin: .bazelversion}, go: {from: checkout}}}\n' \
    ', hints: {programs: {bazel: Bazel fetches ShellCheck., go: it installs addlicense.}}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
}

# bats test_tags=issue:41
@test "programs: the schema takes from, pin and fallback, a fallback only with a pin, and from only as one of its five" {
  printf '1\n' >"${WS}/tools.lock"
  local bad
  for bad in '{x: {from: "https://a.test", fallback: "https://b.test"}}' '{x: {pin: tools.lock}}' \
    '{x: {from: "store:bazel"}}' '{x: {from: "http://a.test"}}' '{x: {from: "https://a.test", pin: tools.lock, fallback: "http://b.test"}}' \
    '{x: {from: checkout, version: 1}}'; do
    programmed "${bad}"
    run "${NQ}" lint "${WS}/.woodpecker"
    assert_failure 1
    assert_line --partial "tools.yml: the ready step's settings aren't what the schema allows"
  done
  programmed '{x: {from: "https://a.test/x", pin: tools.lock, fallback: "https://b.test/x"}}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
}

# bats test_tags=issue:41
@test "programs: lint warns on a program with no pin and an image with no fixed tag or digest, and --strict fails on it" {
  programmed '{cargo-binstall: {from: "https://example.test/releases/latest/x.tgz"}, typos: {from: cargo-binstall}, rustup: {from: "image:rustlang/rust:nightly"}, hooks: {from: checkout}, jq: {from: "image:steps"}, rg: {from: "image:alpine:3.20"}}' \
    '      images: [steps, "alpine:latest", "ghcr.io/x/tools", "localhost:5000/tools:1.2", "ghcr.io/x/tools@sha256:abc", "ghcr.io/x/tools:next"]\n' \
    ', images: {steps: s., "alpine:latest": a., "ghcr.io/x/tools": b., "localhost:5000/tools:1.2": c., "ghcr.io/x/tools@sha256:abc": d., "ghcr.io/x/tools:next": e.}'
  local fix='so the steps may get another version of it any day: add pin, the file that pins its version'
  local tag='so what it holds may change any day: give it a version tag or a digest'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_line "tools.yml: warning: its ready step's program cargo-binstall has no pin, ${fix}"
  assert_line "tools.yml: warning: its ready step's program typos has no pin, ${fix}"
  assert_line "tools.yml: warning: its ready step's program rustup comes from the image rustlang/rust:nightly, which has no fixed tag or digest, ${tag}"
  assert_line "tools.yml: warning: its ready step's image alpine:latest has no fixed tag or digest, ${tag}"
  assert_line "tools.yml: warning: its ready step's image ghcr.io/x/tools has no fixed tag or digest, ${tag}"
  assert_line "tools.yml: warning: its ready step's image ghcr.io/x/tools:next has no fixed tag or digest, ${tag}"
  # A bare name, a fixed tag (a registry's port is no tag), a digest; a program from the checkout or an image: no warning.
  refute_line --partial 'image steps'
  refute_line --partial 'localhost:5000'
  refute_line --partial 'sha256'
  refute_line --partial 'alpine:3.20'
  refute_line --partial 'program hooks'
  refute_line --partial 'program jq'
  assert_line --partial 'all as the schema says'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line 'naqsha lint: a warning fails it (--strict)'
}

# bats test_tags=issue:41
@test "programs: explain shows each with its source, pin and fallback, --json carries them, paths counts each pin" {
  printf '1\n' >"${WS}/tools.lock"
  programmed '{bazel: {from: "image:steps", pin: .bazelversion}, shellcheck: {from: bazel, pin: tools.lock}, hooks: {from: checkout}, cli: {from: "https://get.example.test/cli", pin: tools.lock, fallback: "https://mirror.example.test/cli"}}'
  run "${NQ}" explain "${WS}/.woodpecker" --base https://example.test/r/
  assert_success
  assert_line '    program bazel: from the image steps, pinned in [.bazelversion](https://example.test/r/.bazelversion) — a step runs it.'
  assert_line '    program shellcheck: through bazel, pinned in [tools.lock](https://example.test/r/tools.lock) — a step runs it.'
  assert_line '    program hooks: from the checkout, no pin — a step runs it.'
  assert_line '    program cli: from https://get.example.test/cli, pinned in [tools.lock](https://example.test/r/tools.lock), else from https://mirror.example.test/cli — a step runs it.'
  run bash -c '"$1" explain "$2" --json | jq -c ".workflows[] | select(.workflow == \"tools\") | .ready | (.settings.programs.cli, [.needs[] | select(.path[0] == \"programs\") | .need])"' _ "${NQ}" "${WS}/.woodpecker"
  assert_line '{"from":"https://get.example.test/cli","pin":"tools.lock","fallback":"https://mirror.example.test/cli"}'
  assert_line '["programs.bazel","programs.cli","programs.hooks","programs.shellcheck"]'
  run "${NQ}" paths "${WS}/.woodpecker" tools
  assert_line 'tools.lock'
  assert_line '.bazelversion'
}

# run_once <programs> <once> <why.once>: a workflow, tools, with steps lint and test, whose ready
# step lists those programs (each with its reason) and once.
run_once() {
  workflow tools "steps:
  - name: ready
    image: naqsha
    settings:
      does: Lints and tests the change.
      leaves: []
      programs: $1
      once: $2
      why: {programs: $(yq -o=json -I=0 'map_values("a step runs it.")' <<<"$1"), once: $3}
  - {name: lint, image: bash, commands: [make lint]}
  - {name: test, image: bash, commands: [make test]}"
}

# bats test_tags=issue:83
@test "program steps: the schema takes steps, compiled and once; explain says each, --json carries them" {
  run_once '{bazel: {from: checkout, steps: [lint, test]}, addlicense: {from: checkout, compiled: true}, jq: {from: checkout}}' '[bazel]' \
    '{bazel: Bazel takes a minute to start.}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '    program bazel: from the checkout, no pin, run by steps lint, test — a step runs it.'
  assert_line '    program addlicense: from the checkout, no pin, built from source each run — a step runs it.'
  assert_line '    program jq: from the checkout, no pin — a step runs it.'
  assert_line '    once bazel: the steps of one run start it only once — Bazel takes a minute to start.'
  run bash -c '"$1" explain "$2" --json | jq -c ".workflows[] | select(.workflow == \"tools\") | .ready | (.settings.programs.bazel, .settings.programs.addlicense, .settings.once, [.needs[] | select(.path[0] == \"once\") | .why])"' _ "${NQ}" "${WS}/.woodpecker"
  assert_line '{"from":"checkout","steps":["lint","test"]}'
  assert_line '{"from":"checkout","compiled":true}'
  assert_line '["bazel"]'
  assert_line '["Bazel takes a minute to start."]'
  # steps is a list of names, compiled is true or false, once is a list of names, each once.
  local bad
  for bad in '{x: {from: checkout, steps: lint}}' '{x: {from: checkout, compiled: yes-please}}'; do
    run_once "${bad}" '[]' '{}'
    run "${NQ}" lint "${WS}/.woodpecker"
    assert_failure 1
    assert_line --partial "tools.yml: the ready step's settings aren't what the schema allows"
  done
  run_once '{x: {from: checkout}}' '[x, x]' '{x: it is slow.}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --partial "tools.yml: the ready step's settings aren't what the schema allows"
}

# bats test_tags=issue:83
@test "program steps: lint fails on a program's step that isn't there, a once that is no program, and a once with no reason" {
  run_once '{bazel: {from: checkout, steps: [lint, deploy]}, go: {from: checkout}}' '[bazel, buck, go]' \
    '{bazel: it is slow., buck: it is slow.}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "tools.yml: its ready step's programs.bazel is run by step deploy, which no step after ready is: name one of lint, test"
  assert_line "tools.yml: its ready step's once names buck, which isn't a program on its list: add buck to programs, with its from, or take it off once"
  assert_line --partial "tools.yml: the ready step's need once.go has no reason"
  refute_line --partial 'once names bazel'
  refute_line --partial 'once names go'
  # A program under hints is on the list too.
  workflow tools 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Lints the change.
      leaves: []
      once: [bazel]
      hints: {programs: {bazel: {from: checkout}}}
      why: {once: {bazel: it is slow.}, hints: {programs: {bazel: a step runs it.}}}
  - {name: lint, image: bash, commands: [make lint]}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
}

@test "paths: a workflow named as a folder in the current directory is the workflow, not the folder" {
  printf '1\n' >"${WS}/tools.lock"
  programmed '{cli: {from: "https://get.example.test/cli", pin: tools.lock}}'
  mkdir -p "${BATS_TEST_TMPDIR}/cwd/tools"
  cd "${BATS_TEST_TMPDIR}/cwd"
  run "${NQ}" paths "${WS}/.woodpecker" tools
  assert_success
  assert_line 'tools.lock'
  refute_line 'tools/**'
}

# bats test_tags=issue:40
@test "check programs: lint warns on a check's tool or via that the map doesn't say the source of, and --strict fails on it" {
  mkdir -p "${WS}/tools/lint" "${WS}/scratch"
  printf 'lint:\n\ttools/hook\n' >"${WS}/Makefile"
  printf '#!/bin/sh\n' >"${WS}/tools/hook"
  printf '#!/bin/sh\n' >"${WS}/tools/lint/check-portable"
  printf '#!/bin/sh\n' >"${WS}/scratch/check-untracked"
  printf '#!/bin/sh\n' >"${WS}/check-root"
  git -C "${WS}" add Makefile tools
  mkdir -p "${WS}/.woodpecker"
  cat >"${WS}/.woodpecker/pr.yml" <<'YAML'
steps:
  - name: ready
    image: naqsha
    settings:
      does: Lints the change.
      leaves: []
      programs:
        prek: {from: "image:alpine:3.20"}
      hints:
        programs:
          go: {from: "image:golang:1.23"}
      runs:
        lint: ["Makefile: lint", tools/hook]
      why:
        programs: {prek: Each check runs in it.}
        hints: {programs: {go: The vet check runs it.}}
      checks:
        sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, via: [prek, bazel], files: changed}
        vet: {does: Finds Go mistakes., step: lint, tool: go vet, files: changed}
        hook: {does: Runs the hook., step: lint, tool: hook, files: changed}
        portable: {does: Finds GNU-only flags., step: lint, tool: check-portable, via: [prek], files: changed}
        path: {does: Runs a script by its path., step: lint, tool: ./tools/lint/check-portable --all, files: every}
        root: {does: Runs a script at the root., step: lint, tool: check-root, files: every}
        untracked: {does: Runs a script git doesn't track., step: lint, tool: check-untracked, files: every}
  - {name: lint, image: bash, commands: [make lint]}
YAML
  local fix='so the map doesn'"'"'t say where it comes from: add'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_line "pr.yml: warning: its ready step's check sh runs shellcheck, which isn't under programs, a file in the checkout, or in its step's runs, ${fix} shellcheck under programs, with its from"
  assert_line "pr.yml: warning: its ready step's check sh runs bazel, which isn't under programs, a file in the checkout, or in its step's runs, ${fix} bazel under programs, with its from"
  assert_line "pr.yml: warning: its ready step's check untracked runs check-untracked, which isn't under programs, a file in the checkout, or in its step's runs, ${fix} check-untracked under programs, with its from"
  # On the list (at the top, or under hints), in runs, or a file in the checkout: no warning.
  refute_line --partial 'runs prek'
  refute_line --partial 'runs go'
  refute_line --partial 'runs hook'
  refute_line --partial 'runs check-portable'
  refute_line --partial 'runs tools/lint/check-portable'
  refute_line --partial 'runs check-root'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line 'naqsha lint: a warning fails it (--strict)'
}

# bats test_tags=issue:40
@test "check programs: explain --checks shows each check's programs and their source, --json carries them, and no column without programs" {
  mkdir -p "${WS}/tools"
  printf '#!/bin/sh\n' >"${WS}/tools/check-portable"
  printf '1\n' >"${WS}/tools.lock"
  git -C "${WS}" add tools
  checked pr pull-request '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, via: [prek], files: changed}, portable: {does: Finds GNU-only flags., step: lint, tool: check-portable, files: changed}, md: {does: Finds long lines., step: lint, tool: markdownlint, files: changed}}' \
    '{prek: {from: "image:alpine:3.20"}, shellcheck: {from: bazel, pin: tools.lock}, bazel: {from: "https://get.example.test/bazel", pin: tools.lock, fallback: "https://mirror.example.test/bazel"}}'
  run "${NQ}" explain "${WS}/.woodpecker" --checks
  assert_success
  assert_output '| Tool | Check | pull-request | What it finds | Programs |
| --- | --- | --- | --- | --- |
| check-portable | portable | changed (pr) | Finds GNU-only flags. | check-portable: a file in the checkout, tools/check-portable |
| markdownlint | md | changed (pr) | Finds long lines. | markdownlint: not on the map |
| shellcheck (in prek) | sh | changed (pr) | Finds shell mistakes. | shellcheck: through bazel, pinned in tools.lock; prek: from the image alpine:3.20 |'
  run bash -c '"$1" explain "$2" --checks --json | jq -c ".checks[] | .programs"' _ "${NQ}" "${WS}/.woodpecker"
  assert_line '[{"program":"check-portable","source":"checkout","path":"tools/check-portable"}]'
  assert_line '[{"program":"markdownlint","source":null}]'
  assert_line '[{"program":"shellcheck","source":"programs","from":"bazel","pin":"tools.lock"},{"program":"prek","source":"programs","from":"image:alpine:3.20"}]'
  # No workflow lists programs: the table is as it was, and the JSON still says each source.
  checked pr pull-request '{md: {does: Finds long lines., step: lint, tool: markdownlint, files: changed}}'
  run "${NQ}" explain "${WS}/.woodpecker" --checks
  assert_success
  assert_output '| Tool | Check | pull-request | What it finds |
| --- | --- | --- | --- |
| markdownlint | md | changed (pr) | Finds long lines. |'
  run bash -c '"$1" explain "$2" --checks --json | jq -c ".checks[0].programs"' _ "${NQ}" "${WS}/.woodpecker"
  assert_output '[{"program":"markdownlint","source":null}]'
}

# reaching <workflow> <settings lines> [<skip_clone>]: a workflow whose ready step says the lines
# given (reaches, secrets, why), with one step after it.
reaching() {
  workflow "$1" "${3:+skip_clone: true
}steps:
  - name: ready
    image: naqsha
    settings:
      does: Publishes the release.
      leaves: []
$2
  - {name: publish, image: bash, commands: [make publish]}"
}

# github <owner/repo> <status> [<push>]: what fake curl answers for GitHub's API on that repo: its
# permissions, push true or false.
github() {
  printf '{"permissions": {"pull": true, "push": %s}}' "${3:-false}" >"${BATS_TEST_TMPDIR}/gh-$2-${3:-false}.json"
  printf '%s\t%s\t%s\n' "https://api.github.com/repos/$1" "$2" "${BATS_TEST_TMPDIR}/gh-$2-${3:-false}.json" >>"${FAKE_CURL_RULES}"
}

# bats test_tags=issue:45
@test "reaches: the schema takes each place with its access and token, and refuses others" {
  printf 'E2E_REPO=o/e2e\n' >"${WS}/repos.env"
  reaching release '      secrets: {GH_TOKEN: {from_secret: gh}, DOCKER_PASSWORD: {from_secret: docker}, CARGO_TOKEN: {from_secret: cargo}}
      reaches:
        self: {access: write, token: GH_TOKEN}
        github.com/o/docs: {access: read, token: GH_TOKEN}
        repos.env#E2E_REPO: {access: write, token: GH_TOKEN}
        docker.io/dessalines/lemmy: {access: write, token: DOCKER_PASSWORD}
        quay.io/o/app: {access: write, token: DOCKER_PASSWORD}
        crates.io/lemmy_server: {access: write, token: CARGO_TOKEN}
      why:
        secrets: {GH_TOKEN: it pushes., DOCKER_PASSWORD: it pushes images., CARGO_TOKEN: it publishes the crate.}
        reaches:
          self: it pushes the release tag.
          github.com/o/docs: it reads the docs.
          repos.env#E2E_REPO: it pushes to the test repo.
          docker.io/dessalines/lemmy: it pushes the image.
          quay.io/o/app: it pushes the image.
          crates.io/lemmy_server: it publishes the crate.'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  local bad
  for bad in '{self: {access: admin, token: GH_TOKEN}}' '{self: {access: write}}' '{self: {access: read, token: gh_token}}' \
    '{self: {access: read, token: GH_TOKEN, scope: repo}}' '{lemmy: {access: read, token: GH_TOKEN}}' '{"repos.env#e2e": {access: read, token: GH_TOKEN}}'; do
    reaching release "      secrets: {GH_TOKEN: {from_secret: gh}}
      reaches: ${bad}
      why: {secrets: {GH_TOKEN: it pushes.}, reaches: $(yq -o=json -I=0 'map_values("a reason.")' <<<"${bad}")}"
    run "${NQ}" lint "${WS}/.woodpecker"
    assert_failure 1
    assert_line --partial "release.yml: the ready step's settings aren't what the schema allows"
  done
}

# bats test_tags=issue:45
@test "reaches: lint fails on a token the secrets don't list, and a file#NAME whose file or line isn't there" {
  printf 'OTHER=o/x\n' >"${WS}/repos.env"
  reaching release '      secrets: {GH_TOKEN: {from_secret: gh}}
      reaches:
        self: {access: write, token: GH_TOKEN}
        docker.io/o/app: {access: write, token: DOCKER_PASSWORD}
        repos.env#E2E_REPO: {access: read, token: GH_TOKEN}
        gone.env#E2E_REPO: {access: read, token: GH_TOKEN}
      why:
        secrets: {GH_TOKEN: it pushes.}
        reaches: {self: a., docker.io/o/app: b., "repos.env#E2E_REPO": c., "gone.env#E2E_REPO": d.}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "release.yml: its ready step reaches docker.io/o/app with the token DOCKER_PASSWORD, which its secrets don't list: add DOCKER_PASSWORD under secrets, with its from_secret, or fix the token"
  assert_line "release.yml: its ready step reaches repos.env#E2E_REPO, but repos.env has no E2E_REPO= line: write E2E_REPO=<owner>/<repo> there, or fix the key"
  assert_line "release.yml: its ready step reaches gone.env#E2E_REPO, but gone.env isn't in the checkout: fix the key, or add the file"
  refute_line --partial 'reaches self'
  # With no clone, a file#NAME can't be read.
  printf 'E2E_REPO=o/e2e\n' >"${WS}/repos.env"
  reaching gate '      secrets: {GH_TOKEN: {from_secret: gh}}
      reaches: {repos.env#E2E_REPO: {access: read, token: GH_TOKEN}}
      why: {secrets: {GH_TOKEN: a.}, reaches: {"repos.env#E2E_REPO": b.}}' noclone
  rm "${WS}/.woodpecker/release.yml"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "gate.yml: has no clone, but its ready step reaches repos.env#E2E_REPO, which reads repos.env from the checkout, which it doesn't have: name the repo as github.com/<owner>/<repo>, or give the workflow a clone"
}

# bats test_tags=issue:45
@test "reaches: ready asks GitHub whether each token reaches its repo with its access, and never prints a token" {
  export CI_REPO=o/self CI_FORGE_URL=https://github.com CI_REPO_URL=https://github.com/o/self CI_FORGE_TYPE=github
  printf 'E2E_REPO="o/e2e"\n' >"${WS}/repos.env"
  github o/self 200 true
  github o/e2e 200 false
  github o/docs 200 false
  github o/private 404
  plugin '{"secrets": {"GH_TOKEN": "gh-secret-value", "E2E_TOKEN": "e2e-secret-value"},
    "reaches": {"self": {"access": "write", "token": "GH_TOKEN"}, "github.com/o/docs": {"access": "read", "token": "E2E_TOKEN"},
      "repos.env#E2E_REPO": {"access": "write", "token": "E2E_TOKEN"}, "github.com/o/private": {"access": "read", "token": "E2E_TOKEN"}}}'
  assert_failure 1
  assert_line 'ready: reaches self: GH_TOKEN can write github.com/o/self'
  assert_line 'ready: reaches github.com/o/docs: E2E_TOKEN can read github.com/o/docs'
  assert_line "ready: MISSING reaches repos.env#E2E_REPO: E2E_TOKEN can only read github.com/o/e2e, and the steps write to it. To fix it: Give E2E_TOKEN's account write access to github.com/o/e2e, or set a E2E_TOKEN that has it."
  assert_line "ready: MISSING reaches github.com/o/private: E2E_TOKEN can't reach github.com/o/private (HTTP 404). To fix it: Give E2E_TOKEN's account access to github.com/o/private, or set a E2E_TOKEN that has it."
  assert_line "ready: test doesn't run: 2 of its needs missing: reaches repos.env#E2E_REPO; reaches github.com/o/private"
  refute_output --partial secret-value
  run grep -c 'GET https://api.github.com/repos/o/self auth=Bearer gh-secret-value' "${FAKE_CURL_LOG}"
  assert_output 1
}

# bats test_tags=issue:45
@test "reaches: a token whose secret is missing fails once, under secrets; GitHub down, or no line in the file, fails" {
  export CI_REPO=o/self CI_FORGE_URL=https://github.com CI_REPO_URL=https://github.com/o/self CI_FORGE_TYPE=github
  printf 'OTHER=o/x\n' >"${WS}/repos.env"
  github o/self 503
  plugin '{"placeholder": "not-set", "secrets": {"GH_TOKEN": "not-set", "E2E_TOKEN": "e2e"},
    "reaches": {"github.com/o/a": {"access": "write", "token": "GH_TOKEN"}, "self": {"access": "read", "token": "E2E_TOKEN"},
      "repos.env#E2E_REPO": {"access": "read", "token": "E2E_TOKEN"}, "github.com/o/b": {"access": "read", "token": "NONE"}}}'
  assert_failure 1
  assert_line 'ready: note: reaches github.com/o/a: not checked, as its token, GH_TOKEN, is missing (above)'
  assert_line "ready: MISSING reaches self: GitHub doesn't answer (HTTP 503). To fix it: Check this machine's network and GitHub's status, then run the pipeline again."
  assert_line "ready: MISSING reaches repos.env#E2E_REPO: repos.env has no E2E_REPO= line that names a repo as <owner>/<repo>. To fix it: Write E2E_REPO=<owner>/<repo> in repos.env."
  assert_line "ready: MISSING reaches github.com/o/b: its token, NONE, isn't under the ready step's secrets. To fix it: Add NONE under the ready step's secrets, with its from_secret."
  assert_line "ready: test doesn't run: 4 of its needs missing: secret GH_TOKEN; reaches self; reaches repos.env#E2E_REPO; reaches github.com/o/b"
  run grep -c 'repos/o/a' "${FAKE_CURL_LOG}"
  assert_output 0
}

# bats test_tags=issue:45
@test "reaches: a place not on GitHub goes to the extension, with self on another forge; with none, it is noted" {
  export CI_REPO=o/self CI_FORGE_URL=https://codeberg.org CI_REPO_URL=https://codeberg.org/o/self CI_FORGE_TYPE=forgejo
  github o/docs 200 false
  cat >"${WS}/ext-reach" <<'EOF'
#!/usr/bin/env bash
case $1 in
  schema) echo '{"properties": {}}' ;;
  check) jq -r '.needs.reaches | to_entries[] | "ext: reaches \(.key): \(.value.access) with \(.value.token), which is \(env[.value.token])"' ;;
  *) exit 2 ;;
esac
EOF
  chmod +x "${WS}/ext-reach"
  local reaches='"reaches": {"self": {"access": "write", "token": "GH_TOKEN"}, "docker.io/o/app": {"access": "write", "token": "DOCKER_PASSWORD"},
    "github.com/o/docs": {"access": "read", "token": "GH_TOKEN"}}'
  plugin '{"extension": "./ext-reach", "secrets": {"GH_TOKEN": "gh", "DOCKER_PASSWORD": "dk"}, '"${reaches}"'}'
  assert_success
  assert_line 'ext: reaches self: write with GH_TOKEN, which is gh'
  assert_line 'ext: reaches docker.io/o/app: write with DOCKER_PASSWORD, which is dk'
  refute_line --partial 'ext: reaches github.com/o/docs'
  assert_line 'ready: reaches github.com/o/docs: GH_TOKEN can read github.com/o/docs'
  unset PLUGIN_EXTENSION
  plugin '{"secrets": {"GH_TOKEN": "gh", "DOCKER_PASSWORD": "dk"}, '"${reaches}"'}'
  assert_success
  assert_line "ready: note: reaches self: not checked: this repo isn't on GitHub, or Woodpecker didn't say which it is (CI_REPO), and no extension is set to check it"
  assert_line 'ready: note: reaches docker.io/o/app: not checked: Naqsha checks only repos on GitHub, and no extension is set to check it'
  assert_line 'ready: test has all it needs'
  # On GitHub, self is Naqsha's to check, and isn't handed over.
  export CI_FORGE_URL=https://github.com CI_REPO_URL=https://github.com/o/self CI_FORGE_TYPE=github
  github o/self 200 true
  plugin '{"extension": "./ext-reach", "secrets": {"GH_TOKEN": "gh", "DOCKER_PASSWORD": "dk"}, '"${reaches}"'}'
  assert_success
  assert_line 'ready: reaches self: GH_TOKEN can write github.com/o/self'
  refute_line --partial 'ext: reaches self'
}

# bats test_tags=issue:45
@test "reaches: explain lists each place with its access and token, --json carries them, paths counts a file#NAME's file" {
  printf 'E2E_REPO=o/e2e\n' >"${WS}/repos.env"
  reaching release '      secrets: {GH_TOKEN: {from_secret: gh}, DOCKER_PASSWORD: {from_secret: docker}}
      reaches:
        self: {access: write, token: GH_TOKEN}
        repos.env#E2E_REPO: {access: read, token: GH_TOKEN}
        docker.io/o/app: {access: write, token: DOCKER_PASSWORD}
      why:
        secrets: {GH_TOKEN: it pushes., DOCKER_PASSWORD: it pushes images.}
        reaches: {self: it pushes the tag., "repos.env#E2E_REPO": it reads the test repo., docker.io/o/app: it pushes the image.}'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '    reaches self (this repo): write, with the token GH_TOKEN — it pushes the tag.'
  assert_line "    reaches repos.env#E2E_REPO (the repo repos.env's E2E_REPO line names): read, with the token GH_TOKEN — it reads the test repo."
  assert_line '    reaches docker.io/o/app: write, with the token DOCKER_PASSWORD — it pushes the image.'
  run bash -c '"$1" explain "$2" --json | jq -c ".workflows[0].ready | (.settings.reaches.\"docker.io/o/app\", [.needs[] | select(.path[0] == \"reaches\") | .need])"' _ "${NQ}" "${WS}/.woodpecker"
  assert_line '{"access":"write","token":"DOCKER_PASSWORD"}'
  assert_line '["reaches[\"docker.io/o/app\"]","reaches[\"repos.env#E2E_REPO\"]","reaches.self"]'
  run "${NQ}" paths "${WS}/.woodpecker" release
  assert_line 'repos.env'
}

# bats test_tags=issue:54
@test "reaches pin: a repo the steps read can have a pin, and needs no token; writing needs one" {
  printf '[submodule "translations"]\n\turl = https://github.com/LemmyNet/lemmy-translations.git\n' >"${WS}/.gitmodules"
  printf 'WEB_COMMITID=c2e1a30\n' >"${WS}/.woodpecker.env"
  reaching release '      secrets: {GH_TOKEN: {from_secret: gh}}
      reaches:
        github.com/LemmyNet/lemmy-translations: {access: read, pin: .gitmodules}
        github.com/opencloud-eu/web: {access: read, token: GH_TOKEN, pin: .woodpecker.env}
        github.com/o/docs: {access: read}
      why:
        secrets: {GH_TOKEN: it reads the runner.}
        reaches: {github.com/LemmyNet/lemmy-translations: it builds the translations., github.com/opencloud-eu/web: it runs the UI tests., github.com/o/docs: it reads the docs.}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  local bad
  for bad in '{github.com/o/t: {access: write, pin: .gitmodules}}' '{github.com/o/t: {access: read, pin: /etc/x}}'; do
    reaching release "      reaches: ${bad}
      why: {reaches: $(yq -o=json -I=0 'map_values("a reason.")' <<<"${bad}")}"
    run "${NQ}" lint "${WS}/.woodpecker"
    assert_failure 1
    assert_line --partial "release.yml: the ready step's settings aren't what the schema allows"
  done
}

# bats test_tags=issue:54
@test "reaches pin: lint fails on a pin not in the checkout, or in a workflow with no clone, and warns on one that doesn't name the repo" {
  printf 'OTHER=1\n' >"${WS}/versions.env"
  reaching release '      reaches:
        github.com/o/translations: {access: read, pin: .gitmodules}
        github.com/o/web: {access: read, pin: versions.env}
      why:
        reaches: {github.com/o/translations: a., github.com/o/web: b.}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "release.yml: its ready step reaches github.com/o/translations pinned in .gitmodules, which isn't in the checkout: fix its pin, or add the file"
  assert_line "release.yml: warning: its ready step reaches github.com/o/web pinned in versions.env, which doesn't name web: check the pin is the file that pins it"
  printf 'WEB_COMMITID=abc\n' >"${WS}/versions.env"
  printf 'url = https://github.com/o/translations\n' >"${WS}/.gitmodules"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  rm "${WS}/.woodpecker/release.yml"
  reaching gate '      reaches: {github.com/o/web: {access: read, pin: versions.env}}
      why: {reaches: {github.com/o/web: b.}}' noclone
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "gate.yml: has no clone, but its ready step reaches github.com/o/web pinned in versions.env, which is in the checkout, which it doesn't have: take the pin off, or give the workflow a clone"
}

# bats test_tags=issue:54
@test "reaches pin: ready reads a repo with no token without one, and fails on one it can't read" {
  github o/public 200
  github o/private 404
  printf '%s\t%s\t%s\n' "https://api.github.com/repos/o/limited" 403 "${BATS_TEST_TMPDIR}/gh-200-false.json" >>"${FAKE_CURL_RULES}"
  plugin '{"secrets": {"GH_TOKEN": "gh-secret-value"},
    "reaches": {"github.com/o/public": {"access": "read", "pin": ".gitmodules"}, "github.com/o/private": {"access": "read"},
      "github.com/o/limited": {"access": "read"}, "github.com/o/docs": {"access": "read", "token": "GH_TOKEN"}}}'
  assert_failure 1
  assert_line 'ready: reaches github.com/o/public: github.com/o/public can be read without a token'
  assert_line "ready: MISSING reaches github.com/o/private: github.com/o/private can't be read without a token (HTTP 404): it is private, or isn't there. To fix it: Give it a token that can read it, or fix the repo's name."
  assert_line "ready: MISSING reaches github.com/o/limited: GitHub won't answer without a token (HTTP 403), as it limits how often it is asked. To fix it: Run the pipeline again later, or give it a token, one of the ready step's secrets."
  run grep -c 'GET https://api.github.com/repos/o/public auth=$' "${FAKE_CURL_LOG}"
  assert_output 1
  run grep -c 'GET https://api.github.com/repos/o/docs auth=Bearer gh-secret-value' "${FAKE_CURL_LOG}"
  assert_output 1
}

# bats test_tags=issue:54
@test "reaches pin: explain shows each repo with its pin, --json carries it, paths counts the pin" {
  printf 'url = https://github.com/o/translations\n' >"${WS}/.gitmodules"
  reaching release '      secrets: {GH_TOKEN: {from_secret: gh}}
      reaches:
        github.com/o/translations: {access: read, pin: .gitmodules}
        github.com/o/translations-private: {access: read, token: GH_TOKEN, pin: .gitmodules}
      why:
        secrets: {GH_TOKEN: it reads them.}
        reaches: {github.com/o/translations: it builds them., github.com/o/translations-private: it builds them too.}'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line --regexp '^    reaches github.com/o/translations: read, pinned in \[\.gitmodules\]\(.*\.gitmodules\), with no token — it builds them\.$'
  assert_line --regexp '^    reaches github.com/o/translations-private: read, pinned in \[\.gitmodules\]\(.*\.gitmodules\), with the token GH_TOKEN — it builds them too\.$'
  run bash -c '"$1" explain "$2" --json | jq -c ".workflows[0].ready.settings.reaches.\"github.com/o/translations\""' _ "${NQ}" "${WS}/.woodpecker"
  assert_output '{"access":"read","pin":".gitmodules"}'
  run "${NQ}" paths "${WS}/.woodpecker" release
  assert_line '.gitmodules'
}

# names_ext: an extension, ./ext-names, that says its short names, as Neev's would, and checks a
# source: the image tools is there, gone isn't, and odd it can't say; and only: the condition holds,
# or doesn't (FAKE_ONLY=not), or it can't say (any other FAKE_ONLY). Each names and only it is
# asked is logged, so a test counts them. Its other words are ./ext's.
names_ext() {
  cat >"${WS}/ext-names" <<'EOF'
#!/usr/bin/env bash
case $1 in
  names)
    echo names >>"${NAMES_LOG}"
    echo '{"services": {"engine": "CI'"'"'s Dagger engine, at ci.engine", "github": "GitHub'"'"'s API, with gh signed in"},
      "images": {"tools": "the tools image, on the registry", "gone": "an image the registry dropped", "odd": "an image nobody can see"},
      "builders": {"dagger": "Dagger'"'"'s own build, on CI'"'"'s engine"},
      "sources": {"cache": "a volume on CI'"'"'s engine", "browsers": "the browsers, in the bucket", "browsers-gone": "browsers the bucket dropped"}, "only": {"main-changed": "a nightly runs only when main changed"},
      "weather": {"sunny": "a place nobody reads"}}' ;;
  source)
    [[ -z ${GH_TOKEN:-} ]] || echo "handed GH_TOKEN" >>"${NAMES_LOG}"
    case $3 in
      tools) echo "the registry has tools"; exit 0 ;;
      gone) echo "the registry has no gone"; exit 1 ;;
      browsers) echo "the bucket has browsers"; exit 0 ;;
      browsers-gone) echo "the bucket has no browsers-gone"; exit 1 ;;
      *) exit 3 ;;
    esac ;;
  only)
    echo "only $2${GH_TOKEN:+ handed GH_TOKEN}" >>"${NAMES_LOG}"
    case ${FAKE_ONLY:-holds} in
      holds) echo "main has a commit its last passed run didn't check"; exit 0 ;;
      not) echo "main has no commit since its last passed run checked it"; exit 1 ;;
      *) exit 3 ;;
    esac ;;
  *) exec ./ext "$@" ;;
esac
EOF
  chmod +x "${WS}/ext-names"
  export NAMES_LOG="${BATS_TEST_TMPDIR}/names-log"
}

# names_flow <name> <settings YAML lines>: a workflow with the ready step's settings given (its
# needs' reasons too), its extension ./ext-names.
names_flow() {
  workflow "$1" 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the tools.
      leaves: []
      extension: ./ext-names
'"$2"'
  - name: build
    image: bash
    commands: [make]'
}

@test "names: lint fails on a short name the extension doesn't declare in its place, and passes one it does" {
  # Issue: #46
  names_ext
  printf 'FROM x\n' >"${WS}/Dockerfile"
  names_flow tools '      services: [engine, "https://ci.example.test/api"]
      images: [tools, steps]
      programs: {jq: {from: "image:tools"}}
      hints: {services: [github]}
      makes: {images: {steps: {build: Dockerfile, builder: [native, dagger]}}}
      why: {services: {engine: the steps use it, "https://ci.example.test/api": the steps use it}, images: {tools: the steps use it, steps: the steps use it},
        programs: {jq: the steps run it}, hints: {services: {github: the steps use it}}}'
  names_flow other '      services: [github]
      why: {services: {github: the steps use it}}'
  run --separate-stderr "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 2 ready steps, all as the schema says'
  assert_equal "${stderr}" ""
  # Asked once for the two workflows that name it.
  run cat "${NAMES_LOG}"
  assert_output names
  names_flow tools '      services: [enginee, "https://ci.example.test/api"]
      images: [toolz, steps]
      programs: {jq: {from: "image:toolx"}}
      hints: {services: [signoz]}
      makes: {images: {steps: {build: Dockerfile, builder: [native, podman]}}}
      why: {services: {enginee: the steps use it, "https://ci.example.test/api": the steps use it}, images: {toolz: the steps use it, steps: the steps use it},
        programs: {jq: the steps run it}, hints: {services: {signoz: the steps use it}}}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "tools.yml: its ready step's services names enginee, which its extension (./ext-names) doesn't declare as a service (it declares engine, github): fix the name, or give the service as a URL"
  assert_line "tools.yml: its ready step's hints.services names signoz, which its extension (./ext-names) doesn't declare as a service (it declares engine, github): fix the name, or give the service as a URL"
  assert_line "tools.yml: its ready step's images names toolz, which no workflow makes and its extension (./ext-names) doesn't declare as an image (it declares gone, odd, tools): fix the name, say it under makes.images in the workflow that builds it, or give it with its registry"
  assert_line "tools.yml: its ready step's programs.jq comes from the image toolx, which no workflow makes and its extension (./ext-names) doesn't declare as an image (it declares gone, odd, tools): fix the name, say it under makes.images in the workflow that builds it, or give it with its registry"
  assert_line "tools.yml: the image steps may be built by podman, which its extension (./ext-names) doesn't declare as a builder (it declares dagger): fix the name, or take podman off its builder list"
  # The URL, the image the workflow makes, and native are no short names of the extension's.
  refute_output --partial 'https://ci.example.test/api, which'
  refute_output --partial 'images names steps'
  refute_output --partial 'built by native'
}

@test "names: an extension with no names keeps any short name, as before, with one note for it, and no warning" {
  # Issue: #46
  printf 'FROM x\n' >"${WS}/Dockerfile"
  workflow one 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds.
      leaves: []
      extension: ./ext
      services: [enginee]
      makes: {images: {steps: {build: Dockerfile, builder: [native, anything]}}}
      why: {services: {enginee: the steps call it}}
  - name: build
    image: bash
    commands: [make]'
  workflow two 'steps:
  - name: ready
    image: naqsha
    settings: {does: Tests., leaves: [], extension: ./ext, images: [whatever], why: {images: {whatever: the steps start it}}}
  - name: test
    image: bash
    commands: [make test]'
  run --separate-stderr "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 2 ready steps, all as the schema says'
  assert_equal "${stderr}" "naqsha lint: note: the extension ./ext doesn't say its short names (./ext names), so lint takes any short name its workflows give"
  run --separate-stderr "${NQ}" explain --json "${WS}/.woodpecker"
  assert_success
  run jq -c '[.workflows[].ready | has("names")]' <<<"${output}"
  assert_output '[false,false]'
}

@test "names: explain says each short name's sentence where it is on the map, and --json carries them" {
  # Issue: #46
  names_ext
  printf 'FROM x\n' >"${WS}/Dockerfile"
  names_flow tools '      services: [engine, "https://ci.example.test/api"]
      images: [tools]
      programs: {jq: {from: "image:tools"}}
      hints: {services: [github]}
      makes: {images: {steps: {build: Dockerfile, builder: [native, dagger]}}}
      why: {services: {engine: the steps use it, "https://ci.example.test/api": the steps use it}, images: {tools: the steps use it},
        programs: {jq: the steps run it}, hints: {services: {github: the steps use it}}}'
  run "${NQ}" explain "${WS}/.woodpecker" --base https://example.test/r/
  assert_success
  assert_line "    services engine: CI's Dagger engine, at ci.engine — the steps use it"
  assert_line "    images tools: the tools image, on the registry — the steps use it"
  assert_line "    services github: GitHub's API, with gh signed in (the steps run without it) — the steps use it"
  assert_line '    built by the first that works here of: native, dagger (ready picks it)'
  assert_line "      dagger: Dagger's own build, on CI's engine"
  assert_line '    service https://ci.example.test/api — the steps use it'
  run "${NQ}" explain --json "${WS}/.woodpecker"
  assert_success
  run jq -c '.workflows[0].ready.names' <<<"${output}"
  assert_output "{\"services\":{\"engine\":\"CI's Dagger engine, at ci.engine\",\"github\":\"GitHub's API, with gh signed in\"},\"images\":{\"tools\":\"the tools image, on the registry\"},\"builders\":{\"dagger\":\"Dagger's own build, on CI's engine\"}}"
}

@test "names: ready asks the extension source image <name> for a program from an image it declares, and nothing else" {
  # Issue: #46
  names_ext
  plugin '{"extension": "./ext-names", "secrets": {"GH_TOKEN": "gh"},
    "programs": {"jq": {"from": "image:tools"}, "yq": {"from": "image:toolx"}, "bazel": {"from": "image:steps"}},
    "makes": {"images": {"steps": {"build": "Dockerfile"}}},
    "hints": {"programs": {"odd": {"from": "image:odd"}}}}'
  assert_success
  assert_line 'ready: program jq: the registry has tools'
  assert_line 'ready: note: program odd: not checked: the extension (./ext-names) couldn'"'"'t say whether the image odd is there (exit status 3)'
  refute_output --partial 'program yq'
  refute_output --partial 'program bazel'
  run grep -c 'handed GH_TOKEN' "${NAMES_LOG}"
  assert_output 2
  run grep -c '^names$' "${NAMES_LOG}"
  assert_output 1
  plugin '{"extension": "./ext-names", "programs": {"gone": {"from": "image:gone"}}}'
  assert_failure 1
  assert_line 'ready: MISSING program gone: the registry has no gone. To fix it: Make the image gone there (./ext-names source image gone), or fix where the map says it comes from.'
  # With no names, it isn't asked.
  plugin '{"extension": "./ext", "programs": {"gone": {"from": "image:gone"}}}'
  assert_success
  refute_output --partial 'program gone'
}

# only_ext_old: ./ext-old, an extension as Neev's is today: it doesn't say its names, its schema has
# only as a kind of its own, and its check prints what it is handed.
only_ext_old() {
  cat >"${WS}/ext-old" <<'EOF'
#!/usr/bin/env bash
case $1 in
  schema) echo '{"properties": {"only": {"description": "its own", "enum": ["main-changed"]}}}' ;;
  check) echo "check: $(jq -c .)" ;;
  explain) jq -r '.needs.only // empty | "only \(.)"' ;;
  *) exit 2 ;;
esac
EOF
  chmod +x "${WS}/ext-old"
}

@test "only: the schema takes only, a name, and keeps its own definition over an extension's" {
  # Issue: #53
  run "${NQ}" schema
  assert_success
  run jq -c '.properties.only | {type, pattern}' <<<"${output}"
  assert_output '{"type":["string","object"],"pattern":"^[a-z][a-z0-9-]*$"}'
  only_ext_old
  cd "${WS}"
  run "${NQ}" schema ./ext-old
  assert_success
  run jq -c '[.properties.only.type, (."$defs".needs.properties | has("only"))]' <<<"${output}"
  assert_output '[["string","object"],false]'
}

@test "only: ready asks the extension, and when the condition doesn't hold writes skip, checks nothing more and passes" {
  # Issue: #53
  names_ext
  plugin '{"extension": "./ext-names", "only": "main-changed", "secrets": {"GH_TOKEN": "gh"}, "files": ["gone.txt"],
    "limits": {"time": "1m"}}'
  # It holds: the steps do their work, and skip is false.
  assert_failure 1
  assert_line "ready: only main-changed: main has a commit its last passed run didn't check"
  assert_line --partial 'ready: MISSING file gone.txt'
  run jq -c '{skip, limits}' "${WS}/.naqsha/settings.json"
  assert_output '{"skip":false,"limits":{"time":60}}'
  run grep -c '^only main-changed handed GH_TOKEN$' "${NAMES_LOG}"
  assert_output 1
  # It doesn't: skip is true, nothing else is checked, and ready passes.
  rm -rf "${WS}/.naqsha"
  unset PLUGIN_SECRETS PLUGIN_LIMITS
  export FAKE_ONLY=not
  plugin '{"extension": "./ext-names", "only": "main-changed", "files": ["gone.txt"], "settings": {"file": "c.json", "keys": ["a"], "to": "out/s.json"}}'
  assert_success
  assert_line "ready: only main-changed: it doesn't hold: main has no commit since its last passed run checked it"
  assert_line 'ready: test skips its work: skip is true in out/s.json, so the steps after ready pass without it'
  refute_output --partial 'gone.txt'
  refute_output --partial 'c.json'
  run jq -c . "${WS}/out/s.json"
  assert_output '{"skip":true}'
}

@test "only: when the extension can't say, or doesn't declare the name, or there is none, the steps do their work, with a note" {
  # Issue: #53
  names_ext
  export FAKE_ONLY=odd
  plugin '{"extension": "./ext-names", "only": "main-changed"}'
  assert_success
  assert_line "ready: note: only main-changed: not checked: the extension (./ext-names) couldn't say whether it holds (exit status 3); the steps do their work"
  assert_line 'ready: test has all it needs'
  run jq -c . "${WS}/.naqsha/settings.json"
  assert_output '{"skip":false}'
  plugin '{"extension": "./ext-names", "only": "weekly"}'
  assert_success
  assert_line "ready: note: only weekly: not checked: the extension (./ext-names) doesn't declare it under only (./ext-names names); the steps do their work"
  run grep -c '^only weekly' "${NAMES_LOG}"
  assert_output 0
  unset PLUGIN_EXTENSION
  plugin '{"only": "main-changed"}'
  assert_success
  assert_line 'ready: note: only main-changed: not checked: no extension is set to check it; the steps do their work'
  assert_line 'ready: test has all it needs'
}

@test "only: with an extension that doesn't say its names, only is handed to its check, as before" {
  # Issue: #53
  only_ext_old
  plugin '{"extension": "./ext-old", "only": "main-changed"}'
  assert_success
  assert_line 'check: {"needs":{"only":"main-changed"},"hints":{}}'
  refute_output --partial 'ready: only'
  refute_output --partial 'ready: note: only'
  assert [ ! -e "${WS}/.naqsha/settings.json" ]
  # lint takes it, and explain says it, its extension's explain too.
  workflow nightly 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs at night.
      leaves: []
      extension: ./ext-old
      only: main-changed
      why: {only: It runs only when main changed.}
  - name: night
    image: bash
    commands: [make]'
  run --separate-stderr "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_line '    only: main-changed — It runs only when main changed.'
  assert_line '    only main-changed'
}

@test "only: lint fails on a name the extension doesn't declare, and on only with no extension" {
  # Issue: #53
  names_ext
  names_flow nightly '      only: main-changed
      why: {only: It runs only when main changed.}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  names_flow nightly '      only: main-changd
      why: {only: It runs only when main changed.}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output "nightly.yml: its ready step's only names main-changd, which its extension (./ext-names) doesn't declare as a condition (it declares main-changed): fix the name, or take only off"
  workflow nightly 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs at night.
      leaves: []
      only: main-changed
      why: {only: It runs only when main changed.}
  - name: night
    image: bash
    commands: [make]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output "nightly.yml: its ready step's only names main-changed, a condition only an extension checks, and its ready step has no extension: set one that declares main-changed under only, or take only off"
  # Its reason is at why.only.
  names_flow nightly '      only: main-changed'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output "nightly.yml: the ready step's need only has no reason: add why.only, a plain sentence on why the steps need it"
}

@test "only: explain shows the condition with the extension's sentence, and --json carries it" {
  # Issue: #53
  names_ext
  names_flow nightly '      only: main-changed
      why: {only: It runs only when main changed.}'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '    only: main-changed: a nightly runs only when main changed — It runs only when main changed.'
  # The extension's explain isn't handed it: it is Naqsha's.
  refute_line '    only main-changed'
  run "${NQ}" explain --json "${WS}/.woodpecker"
  assert_success
  run jq -c '.workflows[0].ready | [.names.only, (.needs[] | select(.need == "only") | {need, path, why}), .settings.only]' <<<"${output}"
  assert_output '[{"main-changed":"a nightly runs only when main changed"},{"need":"only","path":["only"],"why":"It runs only when main changed."},"main-changed"]'
}

# steps_ext: ./ext-steps, an extension that declares two conditions, each for one step: has-conflicts
# doesn't hold (the change has none), and tests-ran does. Each only it is asked is logged. Its other
# words are ./ext's.
steps_ext() {
  cat >"${WS}/ext-steps" <<'EOF'
#!/usr/bin/env bash
case $1 in
  names) echo '{"only": {"has-conflicts": "the change has a merge conflict", "tests-ran": "a test ran"}}' ;;
  only)
    echo "only $2" >>"${NAMES_LOG}"
    case $2 in
      has-conflicts) echo "the change has no conflict"; exit 1 ;;
      tests-ran) echo "the tests ran"; exit 0 ;;
      *) exit 3 ;;
    esac ;;
  *) exec ./ext "$@" ;;
esac
EOF
  chmod +x "${WS}/ext-steps"
  export NAMES_LOG="${BATS_TEST_TMPDIR}/names-log"
}

# steps_flow <settings YAML lines>: a workflow whose ready step's extension is ./ext-steps, with the
# steps conflicts and report after it.
steps_flow() {
  workflow w 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Fixes merge conflicts, runs the tests, and builds their report.
      leaves: []
      extension: ./ext-steps
'"$1"'
  - name: conflicts
    image: bash
    commands: [make fix]
  - name: report
    image: bash
    commands: [make report]'
}

@test "only by step: ready writes each step's answer under skips, asks each condition once, and checks every need" {
  # Issue: #84
  steps_ext
  plugin '{"extension": "./ext-steps", "only": {"conflicts": "has-conflicts", "merge": "has-conflicts", "report": "tests-ran"},
    "files": ["gone.txt"], "limits": {"time": "1m"}}'
  # A step's condition that doesn't hold stops no other need: the missing file still fails ready.
  assert_failure 1
  assert_line "ready: only conflicts (has-conflicts): it doesn't hold: the change has no conflict"
  assert_line 'ready: step conflicts skips its work: skips.conflicts is true, so it passes without it'
  assert_line --partial 'ready: only report (tests-ran): the tests ran'
  assert_line --partial 'ready: MISSING file gone.txt'
  refute_line --partial 'ready: test skips its work'
  run jq -c '{skip, skips, limits}' "${WS}/.naqsha/settings.json"
  assert_output '{"skip":false,"skips":{"conflicts":true,"merge":true,"report":false},"limits":{"time":60}}'
  # Two steps with one condition: it is asked once.
  run grep -c '^only has-conflicts$' "${NAMES_LOG}"
  assert_output 1
  # With every need there, ready passes, and writes the answers to the settings' to.
  rm -rf "${WS}/.naqsha"
  unset PLUGIN_FILES PLUGIN_LIMITS
  printf '{"a": 1}\n' >"${WS}/c.json"
  plugin '{"extension": "./ext-steps", "only": {"conflicts": "has-conflicts", "report": "tests-ran"}, "settings": {"file": "c.json", "keys": ["a"], "to": "out/s.json"}}'
  assert_success
  assert_line 'ready: test has all it needs'
  run jq -c '{skip, skips}' "${WS}/out/s.json"
  assert_output '{"skip":false,"skips":{"conflicts":true,"report":false}}'
}

@test "only by step: a condition ready can't answer is noted, and that step does its work" {
  # Issue: #84
  steps_ext
  plugin '{"extension": "./ext-steps", "only": {"conflicts": "has-conflicts", "notes": "weekly"}}'
  assert_success
  assert_line "ready: note: only notes (weekly): not checked: the extension (./ext-steps) doesn't declare it under only (./ext-steps names); step notes does its work"
  run grep -c '^only weekly' "${NAMES_LOG}"
  assert_output 0
  run jq -c .skips "${WS}/.naqsha/settings.json"
  assert_output '{"conflicts":true,"notes":false}'
  # An extension that can't say: the step does its work.
  cat >"${WS}/ext-odd" <<'EOF'
#!/usr/bin/env bash
case $1 in
  names) echo '{"only": {"has-conflicts": "the change has a merge conflict"}}' ;;
  only) exit 3 ;;
  *) exec ./ext "$@" ;;
esac
EOF
  chmod +x "${WS}/ext-odd"
  plugin '{"extension": "./ext-odd", "only": {"conflicts": "has-conflicts"}}'
  assert_success
  assert_line "ready: note: only conflicts (has-conflicts): not checked: the extension (./ext-odd) couldn't say whether it holds (exit status 3); step conflicts does its work"
  run jq -c .skips "${WS}/.naqsha/settings.json"
  assert_output '{"conflicts":false}'
  # No extension: noted, and the step does its work.
  unset PLUGIN_EXTENSION
  plugin '{"only": {"conflicts": "has-conflicts"}}'
  assert_success
  assert_line 'ready: note: only conflicts (has-conflicts): not checked: no extension is set to check it; step conflicts does its work'
  run jq -c .skips "${WS}/.naqsha/settings.json"
  assert_output '{"conflicts":false}'
}

@test "only by step: the extension's check isn't handed it, even one that doesn't say its names" {
  # Issue: #84
  only_ext_old
  plugin '{"extension": "./ext-old", "only": {"conflicts": "main-changed"}}'
  assert_success
  refute_output --partial '"only"'
  assert_line "ready: note: only conflicts (main-changed): not checked: the extension (./ext-old) doesn't say its names (./ext-old names); step conflicts does its work"
}

@test "only by step: lint fails on a step no step after ready is, an undeclared condition, a step with no reason, and no extension" {
  # Issue: #84
  steps_ext
  steps_flow '      only: {conflicts: has-conflicts, report: tests-ran}
      why:
        only:
          conflicts: A change with no conflict has nothing to fix.
          report: With no test run there is nothing to report.'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  # A step name no step after ready has.
  steps_flow '      only: {conflicts: has-conflicts, reprot: tests-ran}
      why:
        only:
          conflicts: A change with no conflict has nothing to fix.
          reprot: With no test run there is nothing to report.'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "w.yml: its ready step's only.reprot names the step reprot, which no step after ready is (conflicts, report): fix the name, or take only.reprot off"
  # A condition the extension doesn't declare.
  steps_flow '      only: {conflicts: has-conflict, report: tests-ran}
      why:
        only:
          conflicts: A change with no conflict has nothing to fix.
          report: With no test run there is nothing to report.'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "w.yml: its ready step's only.conflicts names has-conflict, which its extension (./ext-steps) doesn't declare as a condition (it declares has-conflicts, tests-ran): fix the name, or take only.conflicts off"
  # A step with no reason under why.only.<step>.
  steps_flow '      only: {conflicts: has-conflicts, report: tests-ran}
      why:
        only:
          conflicts: A change with no conflict has nothing to fix.'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "w.yml: the ready step's need only.report has no reason: add why.only.report, a plain sentence on why the steps need it"
  # No extension to ask.
  workflow w 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Fixes merge conflicts.
      leaves: []
      only: {conflicts: has-conflicts}
      why: {only: {conflicts: A change with no conflict has nothing to fix.}}
  - name: conflicts
    image: bash
    commands: [make fix]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "w.yml: its ready step's only.conflicts names has-conflicts, a condition only an extension checks, and its ready step has no extension: set one that declares has-conflicts under only, or take only.conflicts off"
}

@test "only by step: explain shows each step's condition with the extension's sentence, and --json carries it" {
  # Issue: #84
  steps_ext
  steps_flow '      only: {conflicts: has-conflicts, report: tests-ran}
      why:
        only:
          conflicts: A change with no conflict has nothing to fix.
          report: With no test run there is nothing to report.'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '    only conflicts: has-conflicts: the change has a merge conflict — A change with no conflict has nothing to fix.'
  assert_line '    only report: tests-ran: a test ran — With no test run there is nothing to report.'
  run "${NQ}" explain --json "${WS}/.woodpecker"
  assert_success
  run jq -c '.workflows[0].ready | [.names.only, .settings.only, [.needs[] | select(.path[0] == "only") | [.path, .why]]]' <<<"${output}"
  assert_output '[{"has-conflicts":"the change has a merge conflict","tests-ran":"a test ran"},{"conflicts":"has-conflicts","report":"tests-ran"},[[["only","conflicts"],"A change with no conflict has nothing to fix."],[["only","report"],"With no test run there is nothing to report."]]]'
}

@test "only: the README says it, with the step's side, and the extension table has only" {
  # Issue: #53
  run grep -c '^| `only <name>` | ' "${NAQSHA_ROOT}/README.md"
  assert_output 1
  run grep -c "jq -r '.skip // false' .naqsha/settings.json" "${NAQSHA_ROOT}/README.md"
  assert_output 1
}

@test "names: the README's extension table has names and source" {
  # Issue: #46
  run grep -c '^| `names` | \|^| `source <kind> <name>` | ' "${NAQSHA_ROOT}/README.md"
  assert_output 2
}

# made_things: OpenCloud's way and Lemmy's: cache-php fills the cache php-deps; purge-cache, on a
# cron, cleans it; test restores from it, and its step cargo_build writes the file lemmy-server,
# which a later step runs.
made_things() {
  printf '{}\n' >"${WS}/composer.lock"
  workflow cache-php 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Fills the cache with the PHP packages.
      leaves: []
      makes:
        caches:
          php-deps: {holds: {composer: composer.lock}, key: composer.lock, note: In the S3 bucket.}
  - name: fill
    image: bash
    commands: [make cache]'
  workflow purge-cache 'when:
  - event: cron
    cron: nightly
steps:
  - name: ready
    image: naqsha
    settings:
      does: Purges the cache.
      leaves: []
      cleans: [php-deps]
      why: {cleans: {php-deps: it drops the old packages.}}
  - name: purge
    image: bash
    commands: [purge]'
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      takes: [php-deps, lemmy-server]
      programs: {composer: {from: "cache:php-deps"}}
      makes:
        files:
          lemmy-server: {path: target/lemmy_server, step: cargo_build}
      why:
        takes: {php-deps: the tests restore the packages., lemmy-server: check_diesel_schema runs it.}
        programs: {composer: the tests install with it.}
  - name: cargo_build
    image: bash
    commands: [cargo build]
  - name: check_diesel_schema
    image: bash
    commands: [target/lemmy_server --check]'
}

@test "makes: the schema takes makes.files and makes.caches, with holds, and the need takes; lint passes them" {
  # Issue: #52
  made_things
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 3 ready steps, all as the schema says'
  run "${NQ}" schema
  run jq -c '[(.properties.makes.properties | keys), (.properties.makes.properties.caches.additionalProperties.properties | keys),
    (.properties.makes.properties.files.additionalProperties.properties | keys), (."$defs".needs.properties.takes.type)]' <<<"${output}"
  assert_output '[["caches","files","images"],["at","cleaned-by","holds","key","note"],["holds","note","path","step"],"array"]'
  # A spec has no other keys, and a program's from takes cache:<name>, not another word.
  workflow odd 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Odd.
      leaves: []
      makes: {caches: {odd: {size: 4}}}
      cleans: [odd]
      why: {cleans: {odd: it drops it.}}
  - name: s
    image: bash
    commands: [x]'
  workflow odder 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Odder.
      leaves: []
      programs: {x: {from: "store:odd", pin: composer.lock}}
      why: {programs: {x: it runs.}}
  - name: s
    image: bash
    commands: [x]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --regexp "^odd\.yml: the ready step's settings aren't what the schema allows: .*size"
  assert_line --regexp "^odder\.yml: the ready step's settings aren't what the schema allows: .*store:odd"
}

@test "makes: lint fails on a thing taken that no workflow makes, one made twice, a name both a file and a cache, and a step that isn't there" {
  # Issue: #52
  made_things
  workflow again 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Fills it again.
      leaves: []
      takes: [nothing]
      hints: {takes: [gone]}
      makes:
        files: {php-deps: {}, both: {step: gone}}
        caches: {both: {}}
      why: {takes: {nothing: the steps read it.}, hints: {takes: {gone: the steps read it.}}}
  - name: fill
    image: bash
    commands: [make]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "php-deps: made by more than one workflow (again.yml, cache-php.yml): one makes it, the others take it (takes)"
  assert_line "again.yml: its ready step's makes names both under both files and caches: give each its own name"
  assert_line "again.yml: its ready step's makes.files.both is written by step gone, which no step after ready is: name one of fill"
  assert_line "again.yml: its ready step's takes names nothing, which no workflow makes: say it under makes.files or makes.caches in the workflow that makes it, or fix the name"
  assert_line "again.yml: its ready step's hints.takes names gone, which no workflow makes: say it under makes.files or makes.caches in the workflow that makes it, or fix the name"
}

@test "makes: lint fails on a program from a cache that doesn't hold it, or that no workflow makes, and warns on no pin for neither" {
  # Issue: #52
  made_things
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      takes: [php-deps]
      programs: {composer: {from: "cache:php-deps"}, phpunit: {from: "cache:php-deps"}, playwright: {from: "cache:browsers"}}
      why:
        takes: {php-deps: the tests restore the packages.}
        programs: {composer: it installs., phpunit: it tests., playwright: it drives the browser.}
  - name: test
    image: bash
    commands: [make test]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "test.yml: its ready step's program phpunit comes from the cache php-deps, whose holds (makes.caches.php-deps in cache-php.yml) doesn't list phpunit: add it there, or fix the program's from"
  assert_line "test.yml: its ready step's programs.playwright comes from the cache browsers, which no workflow makes: say it under makes.caches in the workflow that fills it, or fix the program's from"
  refute_line --partial 'program composer'
  refute_output --partial 'has no pin'
}

@test "makes: a cache made needs a cleaner, on a cron or in its workflow, unless it is kept; a file needs none" {
  # Issue: #52
  made_things
  rm "${WS}/.woodpecker/purge-cache.yml"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output "cache-php.yml: its steps make the cache php-deps, which no workflow cleans: list it under cleans in a workflow that runs on a cron, or in this one, or under keeps when it stays on purpose"
  workflow purge-cache 'steps:
  - name: ready
    image: naqsha
    settings: {does: Purges the cache., leaves: [], cleans: [php-deps], why: {cleans: {php-deps: it drops them.}}}
  - name: purge
    image: bash
    commands: [purge]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output "cache-php.yml: its steps make the cache php-deps, which only purge-cache.yml cleans, on no cron: give that workflow a cron event, so it is cleared on a schedule"
  rm "${WS}/.woodpecker/purge-cache.yml"
  workflow keep 'steps:
  - name: ready
    image: naqsha
    settings: {does: Keeps it., leaves: [], keeps: [php-deps], why: {keeps: {php-deps: it stays.}}}
  - name: s
    image: bash
    commands: [true]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
}

@test "makes: explain shows what each workflow makes and takes, --json carries them, paths counts their files" {
  # Issue: #52
  made_things
  run "${NQ}" explain "${WS}/.woodpecker" --base https://example.test/r/
  assert_success
  assert_line '  makes cache php-deps, keyed by [composer.lock](https://example.test/r/composer.lock)'
  assert_line '    holds composer, pinned in [composer.lock](https://example.test/r/composer.lock)'
  assert_line '    In the S3 bucket.'
  assert_line '  makes file lemmy-server, at target/lemmy_server in the workspace, written by step cargo_build'
  assert_line '    taken by: test'
  assert_line '    takes php-deps: the cache cache-php makes — the tests restore the packages.'
  assert_line '    takes lemmy-server: the file this workflow makes, written by step cargo_build — check_diesel_schema runs it.'
  assert_line '    program composer: from the cache php-deps, no pin — the tests install with it.'
  refute_line --partial 'takes php-deps, '
  run "${NQ}" explain --json "${WS}/.woodpecker"
  assert_success
  run jq -c '[.workflows[] | .ready | {makes, takes}]' <<<"${output}"
  assert_output '[{"makes":{"caches":{"php-deps":{"holds":{"composer":"composer.lock"},"key":"composer.lock","note":"In the S3 bucket.","taken_by":["test"]}}},"takes":null},{"makes":null,"takes":null},{"makes":{"files":{"lemmy-server":{"path":"target/lemmy_server","step":"cargo_build","taken_by":["test"]}}},"takes":[{"name":"php-deps","hint":false,"made_by":{"workflow":"cache-php","kind":"cache"}},{"name":"lemmy-server","hint":false,"made_by":{"workflow":"test","kind":"file"}}]}]'
  run "${NQ}" explain --json "${WS}/.woodpecker"
  run jq -c '[.workflows[1].ready | has("makes"), has("takes")]' <<<"${output}"
  assert_output '[false,false]'
  run "${NQ}" paths "${WS}/.woodpecker"
  assert_line 'composer.lock'
  refute_line --partial 'lemmy_server'
  rm "${WS}/composer.lock"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "cache-php.yml: its ready step's makes names composer.lock, which isn't in the checkout: fix it, or add the file"
}

# keyed_caches: steps-image makes the image steps, named by two files; test keys one cache by a
# file, that image and a program, on the agent's disk, and one by a folder, a glob, a line of an
# env file and the commit, at its service s3; each place clears its cache itself.
keyed_caches() {
  mkdir -p "${WS}/ci" "${WS}/web/src"
  printf 'FROM scratch\n' >"${WS}/ci/Dockerfile"
  printf 'module x\n' >"${WS}/go.sum"
  printf 'go 1.23\n' >"${WS}/go.mod"
  printf 'a\n' >"${WS}/web/src/app.ts"
  printf 'OTHER=1\nWEB_COMMITID=abc123\n' >"${WS}/.woodpecker.env"
  workflow steps-image 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the steps image.
      leaves: []
      makes:
        images:
          steps: {build: ci/Dockerfile, key: [ci/Dockerfile, go.mod]}
  - name: build
    image: bash
    commands: [make image]'
  workflow test 'services:
  - name: s3
    image: minio/minio:RELEASE.2025-01-01T00-00-00Z
steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
      services: [s3]
      programs: {go: {from: "https://go.dev/dl/", pin: go.mod}}
      makes:
        caches:
          test-results: {key: [go.sum, "image:steps", "program:go"], at: agent, cleaned-by: place}
          web-build: {key: [web/, "web/**/*.ts", ".woodpecker.env#WEB_COMMITID", commit], at: s3, cleaned-by: place}
      why:
        services: {s3: the caches live there.}
        programs: {go: the tests run with it.}
  - name: test
    image: bash
    commands: [go test]'
}

@test "keys: the schema takes a cache's key as a list of parts, its at and cleaned-by, and an image's key; a cache its place clears needs no cleaner" {
  # Issue: #82
  run "${NQ}" schema
  run jq -c '[(.properties.makes.properties.caches.additionalProperties.properties | keys),
    .properties.makes.properties.images.additionalProperties.properties.key.type,
    .properties.makes.properties.caches.additionalProperties.properties["cleaned-by"].enum]' <<<"${output}"
  assert_output '[["at","cleaned-by","holds","key","note"],"array",["place"]]'
  keyed_caches
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_line 'naqsha lint: 2 ready steps, all as the schema says'
  refute_output --partial 'no workflow cleans'
  # Without cleaned-by: place, the cache needs a cleaner again.
  sed -i.bak 's/, at: agent, cleaned-by: place}/, at: agent}/' "${WS}/.woodpecker/test.yml"
  rm "${WS}/.woodpecker/test.yml.bak"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "test.yml: its steps make the cache test-results, which no workflow cleans: list it under cleans in a workflow that runs on a cron, or in this one, or under keeps when it stays on purpose"
  workflow odd 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Odd.
      leaves: []
      makes: {caches: {odd: {key: [], at: agent, cleaned-by: engine}}}
  - name: s
    image: bash
    commands: [x]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --regexp "^odd\.yml: the ready step's settings aren't what the schema allows: "
}

@test "keys: lint fails on a key part the checkout or the map doesn't have, an at that is no service nor agent, and cleaned-by: place with no at" {
  # Issue: #82
  keyed_caches
  workflow steps-image 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the steps image.
      leaves: []
      makes:
        images:
          steps: {build: ci/Dockerfile, key: [ci/Dockerfile, ci/gone]}
  - name: build
    image: bash
    commands: [make image]'
  workflow broken 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Breaks it.
      leaves: []
      makes:
        caches:
          a: {key: [gone.sum, src/, "*.nothing", "go.mod#GOVERSION", "image:gone", "program:rust"], at: nowhere, cleaned-by: place}
          b: {key: go.sum, cleaned-by: place}
  - name: s
    image: bash
    commands: [x]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "steps-image.yml: its ready step's makes names ci/gone, which isn't in the checkout: fix it, or add the file"
  assert_line "broken.yml: its ready step's makes names gone.sum, which isn't in the checkout: fix it, or add the file"
  assert_line "broken.yml: its ready step's makes.caches.a.key names src/, a folder that holds no file in the checkout: fix it, or add the files"
  assert_line "broken.yml: its ready step's makes.caches.a.key names *.nothing, which matches no file in the checkout: fix it, or add the files"
  assert_line "broken.yml: its ready step's makes.caches.a.key names go.mod#GOVERSION, but go.mod has no GOVERSION= line: write GOVERSION=<value> there, or fix the key"
  assert_line "broken.yml: its ready step's makes.caches.a.key names image:gone, which no workflow makes: fix the name, or say it under makes.images in the workflow that builds it"
  assert_line "broken.yml: its ready step's makes.caches.a.key names program:rust, which isn't a program on its list: add rust to programs, with its pin, or fix the key"
  assert_line "broken.yml: its ready step's makes.caches.a.at is nowhere, which is neither one of its services nor agent: add nowhere to services, or say agent, the disk of the machine the steps run on"
  assert_line "broken.yml: its ready step's makes.caches.b says cleaned-by: place, but not where it lives: add at, the service it lives at or agent"
  refute_line --partial 'test.yml'
  refute_line --partial 'image:steps'
  # An empty folder, a glob that matches nothing and a missing line fail in a key that passed.
  rm "${WS}/web/src/app.ts"
  printf 'OTHER=1\n' >"${WS}/.woodpecker.env"
  rm "${WS}/.woodpecker/broken.yml"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "test.yml: its ready step's makes.caches.web-build.key names web/, a folder that holds no file in the checkout: fix it, or add the files"
  assert_line "test.yml: its ready step's makes.caches.web-build.key names web/**/*.ts, which matches no file in the checkout: fix it, or add the files"
  assert_line "test.yml: its ready step's makes.caches.web-build.key names .woodpecker.env#WEB_COMMITID, but .woodpecker.env has no WEB_COMMITID= line: write WEB_COMMITID=<value> there, or fix the key"
}

@test "keys: explain shows a cache's key parts and where it lives, and an image's key; --json carries them; paths counts each key file" {
  # Issue: #82
  keyed_caches
  run "${NQ}" explain "${WS}/.woodpecker" --base https://example.test/r/
  assert_success
  assert_line '  makes cache test-results, keyed by [go.sum](https://example.test/r/go.sum), the digest of image steps and the version of program go'
  assert_line '    lives at agent, the disk of the machine the steps run on, which clears it itself'
  assert_line '  makes cache web-build, keyed by every file in [web/](https://example.test/r/web/), every file web/**/*.ts matches, the WEB_COMMITID= line of [.woodpecker.env](https://example.test/r/.woodpecker.env) and the commit'
  assert_line '    lives at s3, which clears it itself'
  assert_line '    named by the content of [ci/Dockerfile](https://example.test/r/ci/Dockerfile), [go.mod](https://example.test/r/go.mod): the same image while none of them changes'
  run "${NQ}" explain --json "${WS}/.woodpecker"
  assert_success
  run jq -c '[(.workflows[] | select(.workflow == "test") | .ready.makes.caches["test-results"] | {key, at, cleaned: .["cleaned-by"]}),
    (.workflows[] | select(.workflow == "steps-image") | .ready.settings.makes.images.steps.key)]' <<<"${output}"
  assert_output '[{"key":["go.sum","image:steps","program:go"],"at":"agent","cleaned":"place"},["ci/Dockerfile","go.mod"]]'
  run "${NQ}" paths "${WS}/.woodpecker"
  assert_success
  assert_line 'go.sum'
  assert_line 'web/**'
  assert_line 'web/**/*.ts'
  assert_line '.woodpecker.env'
  assert_line 'ci/Dockerfile'
  refute_line 'commit'
  refute_line --partial 'image:'
  refute_line --partial 'program:'
}

@test "makes: the plugin notes a name taken that a workflow makes, asks the extension a source it declares, and hands takes to no extension" {
  # Issue: #52
  plugin '{"takes": ["php-deps", "lemmy-server"], "makes": {"files": {"lemmy-server": {"step": "cargo_build"}}}, "programs": {"composer": {"from": "cache:php-deps"}}}'
  assert_success
  assert_line "ready: note: takes php-deps: one a workflow on the map makes (makes.files or makes.caches), which ready can't see from here; not checked"
  assert_line "ready: note: takes lemmy-server: made by this workflow's steps, after ready; not checked here"
  refute_output --partial 'program composer'
  assert_line 'ready: test has all it needs'
  names_ext
  plugin '{"extension": "./ext-names", "takes": ["browsers"], "programs": {"chromium": {"from": "cache:browsers"}}, "hints": {"takes": ["cache"]}}'
  assert_success
  assert_line 'ready: takes browsers: the bucket has browsers'
  assert_line 'ready: program chromium: the bucket has browsers'
  assert_line "ready: note: takes cache: not checked: the extension (./ext-names) couldn't say whether the cache cache is there (exit status 3)"
  refute_output --partial 'widget'
  plugin '{"extension": "./ext-names", "takes": ["browsers-gone"]}'
  assert_failure 1
  assert_line 'ready: MISSING takes browsers-gone: the bucket has no browsers-gone. To fix it: Make the cache browsers-gone there (./ext-names source cache browsers-gone), or fix where the map says it comes from.'
}

@test "makes: with an extension, lint takes a source it declares, fails on one it doesn't, and explain says its sentence" {
  # Issue: #52
  names_ext
  names_flow tools '      takes: [browsers]
      programs: {chromium: {from: "cache:browsers"}}
      why: {takes: {browsers: the tests drive them.}, programs: {chromium: the tests drive it.}}'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_line '    takes browsers: the browsers, in the bucket — the tests drive them.'
  run "${NQ}" explain --json "${WS}/.woodpecker"
  run jq -c '.workflows[0].ready.names.sources' <<<"${output}"
  assert_output '{"browsers":"the browsers, in the bucket"}'
  names_flow tools '      takes: [browserz]
      programs: {chromium: {from: "cache:browserx"}}
      why: {takes: {browserz: the tests drive them.}, programs: {chromium: the tests drive it.}}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "tools.yml: its ready step's takes names browserz, which no workflow makes and its extension (./ext-names) doesn't declare as a source (it declares browsers, browsers-gone, cache): fix the name, or say it under makes.files or makes.caches in the workflow that makes it"
  assert_line "tools.yml: its ready step's programs.chromium comes from the cache browserx, which no workflow makes and its extension (./ext-names) doesn't declare as a source (it declares browsers, browsers-gone, cache): fix the name, or say it under makes.caches in the workflow that fills it"
  # An extension that doesn't say its names keeps any.
  workflow tools 'steps:
  - name: ready
    image: naqsha
    settings: {does: Tests., leaves: [], extension: ./ext, takes: [anything], why: {takes: {anything: the steps use it.}}}
  - name: test
    image: bash
    commands: [make test]'
  run --separate-stderr "${NQ}" lint "${WS}/.woodpecker"
  assert_success
}

# containers_flow <name> <services: block> <ready settings YAML lines>: a workflow that starts
# service containers, with the ready step's settings given.
containers_flow() {
  workflow "$1" "$2"'
steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests against a database.
      leaves: []
'"$3"'
  - name: test
    image: bash
    commands: [make test]'
}

@test "services: lint takes the name of a container in the workflow's services:, a map or a list, with no extension" {
  # Issue: #47
  containers_flow map 'services:
  database:
    image: postgres:18-alpine' '      services: [database]
      why: {services: {database: The tests read and write Postgres.}}'
  containers_flow list 'services:
  - name: mysql
    image: mysql:8.0
  - name: cache
    image: redis@sha256:abc' '      services: [mysql]
      hints: {services: [cache]}
      why: {services: {mysql: The tests read and write MySQL.}, hints: {services: {cache: The tests are faster with it.}}}'
  run --separate-stderr "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 2 ready steps, all as the schema says'
  assert_equal "${stderr}" ""
  # The README's example passes too.
  rm "${WS}/.woodpecker/"*.yml
  sed -n '/^## Service containers/,/^## /p' "${NAQSHA_ROOT}/README.md" | sed -n '/^```yaml/,/^```/p' | sed '1d;$d' >"${WS}/.woodpecker/test.yml"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 1 ready steps, all as the schema says'
}

@test "services: lint fails on a container services doesn't list, and on a bare name that is no container with no extension" {
  # Issue: #47
  containers_flow test 'services:
  database:
    image: postgres:18-alpine
  mail:
    image: axllent/mailpit:v1.20' '      services: [database, other]
      hints: {services: [cache]}
      why: {services: {database: The tests read and write Postgres., other: x}, hints: {services: {cache: y}}}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "test.yml: starts the service container mail (image axllent/mailpit:v1.20), which its ready step's services don't list: add mail under services, with its reason"
  assert_line "test.yml: its ready step's services names other, which is no service container of the workflow (its services:), and its ready step has no extension: start it under the workflow's services:, give it as a URL, or set an extension"
  assert_line "test.yml: its ready step's hints.services names cache, which is no service container of the workflow (its services:), and its ready step has no extension: start it under the workflow's services:, give it as a URL, or set an extension"
  refute_line --partial 'container database'
  refute_line --partial 'names database'
}

@test "services: with an extension, a container isn't a short name of its; one both a container and declared fails" {
  # Issue: #47
  names_ext
  containers_flow test 'services:
  database:
    image: postgres:18-alpine' '      extension: ./ext-names
      services: [database, engine]
      why: {services: {database: The tests read and write Postgres., engine: the steps use it}}'
  run --separate-stderr "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 1 ready steps, all as the schema says'
  containers_flow test 'services:
  github:
    image: postgres:18-alpine' '      extension: ./ext-names
      services: [github]
      why: {services: {github: the steps use it}}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "test.yml: its ready step's services names github, which is both a service container of the workflow (its services:) and a service its extension (./ext-names) declares: rename the container, so the name says one thing"
  refute_line --partial "doesn't declare as a service"
}

@test "services: lint warns on a container's image with no fixed tag or digest, and --strict fails on it" {
  # Issue: #47
  containers_flow test 'services:
  database:
    image: postgres
  cache:
    image: redis:latest
  mail:
    image: axllent/mailpit:v1.20' '      services: [database, cache, mail]
      why: {services: {database: a., cache: b., mail: c.}}'
  local tag='which has no fixed tag or digest, so what it holds may change any day: give it a version tag or a digest'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_line "test.yml: warning: its service container database starts the image postgres, ${tag}"
  assert_line "test.yml: warning: its service container cache starts the image redis:latest, ${tag}"
  refute_line --partial 'container mail'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line 'naqsha lint: a warning fails it (--strict)'
}

@test "services: explain shows each container with its image, --json carries them, and the extension isn't handed one" {
  # Issue: #47
  containers_flow test 'services:
  - name: database
    image: pgautoupgrade/pgautoupgrade:18-alpine
  - name: mail
    image: axllent/mailpit:v1.20' '      extension: ./ext
      services: [database]
      widgets: [w]
      why: {services: {database: The tests read and write Postgres.}, widgets: {w: x}}'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '    services database: the container pgautoupgrade/pgautoupgrade:18-alpine, which the workflow starts — The tests read and write Postgres.'
  assert_line "  starts the service container mail, the image axllent/mailpit:v1.20, which its ready step's services don't list"
  assert_line '    widget w'
  run "${NQ}" explain --json "${WS}/.woodpecker"
  assert_success
  run jq -c '.workflows[0].containers' <<<"${output}"
  assert_output '[{"name":"database","image":"pgautoupgrade/pgautoupgrade:18-alpine","listed":true},{"name":"mail","image":"axllent/mailpit:v1.20","listed":false}]'
  # A workflow with no containers has no containers field.
  workflow plain 'steps:
  - name: ready
    image: naqsha
    settings: {does: Builds., leaves: []}
  - name: build
    image: bash
    commands: [make]'
  run bash -c '"$1" explain --json "$2" | jq -c "[.workflows[] | has(\"containers\")]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_output '[false,true]'
  # The extension's explain is handed only its own kinds.
  cat >"${WS}/ext" <<'X'
#!/usr/bin/env bash
case $1 in
  schema) echo '{"properties": {"widgets": {"type": "array"}}}' ;;
  explain) echo "handed $(jq -c .)" ;;
esac
X
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_line '    handed {"needs":{"widgets":["w"]},"hints":{}}'
}

@test "services: ready checks nothing for a container, and hands the extension only a name it may know" {
  # Issue: #47
  plugin '{"services": ["database"], "hints": {"services": ["cache"]}}'
  assert_success
  assert_line 'ready: note: service database: a container the workflow starts (its services:), with the steps, after ready; not checked here'
  assert_line 'ready: note: service cache: a container the workflow starts (its services:), with the steps, after ready; not checked here'
  assert_line 'ready: test has all it needs'
  run cat "${FAKE_CURL_LOG}"
  refute_output --partial database
  unset PLUGIN_HINTS
  # An extension that says its names is handed those it declares; the others are containers.
  cat >"${WS}/ext-named" <<'X'
#!/usr/bin/env bash
case $1 in
  schema) echo '{"properties": {}}' ;;
  names) echo '{"services": {"engine": "CI'"'"'s engine"}}' ;;
  check) echo "handed $(jq -c .)" ;;
  *) exit 2 ;;
esac
X
  chmod +x "${WS}/ext-named"
  plugin '{"extension": "./ext-named", "services": ["database", "engine"]}'
  assert_success
  assert_line 'ready: note: service database: a container the workflow starts (its services:), with the steps, after ready; not checked here'
  assert_line 'handed {"needs":{"services":["engine"]},"hints":{}}'
  # One that doesn't say its names is handed each, as before.
  cat >"${WS}/ext" <<'X'
#!/usr/bin/env bash
case $1 in
  schema) echo '{"properties": {}}' ;;
  check) echo "handed $(jq -c .)" ;;
  *) exit 2 ;;
esac
X
  plugin '{"extension": "./ext", "services": ["database"]}'
  assert_success
  assert_line 'handed {"needs":{"services":["database"]},"hints":{}}'
  refute_line --partial 'a container the workflow starts'
}

# bats test_tags=issue:49
@test "services: the schema takes a service named by its secret, {secret: NAME}, and lint passes it with its reason" {
  reaching notify '      services: [https://status.example.test, {secret: ROCKETCHAT_WEBHOOK}]
      hints: {services: [{secret: CHAT_HOOK}]}
      secrets:
        ROCKETCHAT_WEBHOOK: {from_secret: rocketchat_talk_webhook}
        CHAT_HOOK: {from_secret: chat_hook}
      why:
        secrets: {ROCKETCHAT_WEBHOOK: It posts the result., CHAT_HOOK: It posts a note.}
        services: {https://status.example.test: It reads the status., "secret:ROCKETCHAT_WEBHOOK": The steps post the result to Rocket.Chat.}
        hints: {services: {"secret:CHAT_HOOK": A note to the chat when it answers.}}'
  run --separate-stderr "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 1 ready steps, all as the schema says'
  # Its reason is at why.services["secret:NAME"]: with none, lint says so.
  reaching notify '      services: [{secret: ROCKETCHAT_WEBHOOK}]
      secrets: {ROCKETCHAT_WEBHOOK: {from_secret: rocketchat_talk_webhook}}
      why: {secrets: {ROCKETCHAT_WEBHOOK: It posts the result.}}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line --partial "notify.yml: the ready step's need services[\"secret:ROCKETCHAT_WEBHOOK\"] has no reason"
  # A secret's name is a variable's; a map with more than secret isn't one.
  reaching notify '      services: [{secret: rocketchat}, {secret: HOOK, url: x}]
      secrets: {HOOK: {from_secret: h}}
      why: {secrets: {HOOK: a.}, services: {"secret:rocketchat": b., "secret:HOOK": c.}}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_output --partial "notify.yml: the ready step's settings aren't what the schema allows"
  # The README's example passes too.
  rm "${WS}/.woodpecker/"*.yml
  sed -n '/^## A service named by its secret/,/^## /p' "${NAQSHA_ROOT}/README.md" | sed -n '/^```yaml/,/^```/p' | sed '1d;$d' >"${WS}/.woodpecker/notify.yml"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 1 ready steps, all as the schema says'
}

# bats test_tags=issue:49
@test "services: lint fails on a service's secret the ready step's secrets don't list, and doesn't take it as a short name" {
  names_ext
  reaching notify '      services: [{secret: ROCKETCHAT_WEBHOOK}]
      hints: {services: [{secret: CHAT_HOOK}]}
      secrets: {GH_TOKEN: {from_secret: gh_token}}
      why: {secrets: {GH_TOKEN: a.}, services: {"secret:ROCKETCHAT_WEBHOOK": b.}, hints: {services: {"secret:CHAT_HOOK": c.}}}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "notify.yml: its ready step's services names the secret ROCKETCHAT_WEBHOOK, which its secrets don't list: add ROCKETCHAT_WEBHOOK under secrets, with its from_secret, or fix the name"
  assert_line "notify.yml: its ready step's hints.services names the secret CHAT_HOOK, which its secrets don't list: add CHAT_HOOK under secrets, with its from_secret, or fix the name"
  refute_line --partial 'no service container'
  # With an extension that says its names, it isn't one of them; nor is it a container.
  reaching notify '      extension: ./ext-names
      services: [{secret: HOOK}]
      secrets: {HOOK: {from_secret: h}}
      why: {secrets: {HOOK: a.}, services: {"secret:HOOK": b.}}'
  run --separate-stderr "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 1 ready steps, all as the schema says'
}

# bats test_tags=issue:49
@test "services: ready checks the address in a service's secret answers, and never prints it" {
  answers 'https://chat.example.test/hooks/*' 200
  plugin '{"secrets": {"ROCKETCHAT_WEBHOOK": "https://chat.example.test/hooks/s3cr3t-path"},
    "services": [{"secret": "ROCKETCHAT_WEBHOOK"}]}'
  assert_success
  assert_line 'ready: service secret:ROCKETCHAT_WEBHOOK: the address in ROCKETCHAT_WEBHOOK answers'
  assert_line 'ready: test has all it needs'
  refute_output --partial s3cr3t
  run grep -c 'GET https://chat.example.test/hooks/s3cr3t-path' "${FAKE_CURL_LOG}"
  assert_output 1
  # One that doesn't answer fails, still without its address.
  unset PLUGIN_SERVICES PLUGIN_SECRETS
  plugin '{"secrets": {"HOOK": "https://down.example.test/s3cr3t"}, "services": [{"secret": "HOOK"}]}'
  assert_failure 1
  assert_line "ready: MISSING service secret:HOOK: the address in HOOK doesn't answer (HTTP 000). To fix it: Start the service, or check this machine's network and the address HOOK holds, then run the pipeline again."
  assert_line "ready: test doesn't run: 1 of its needs missing: service secret:HOOK"
  refute_output --partial s3cr3t
  # As a hint, only noted.
  unset PLUGIN_SERVICES PLUGIN_SECRETS
  plugin '{"secrets": {"HOOK": "https://down.example.test/s3cr3t"}, "hints": {"services": [{"secret": "HOOK"}]}}'
  assert_success
  assert_line "ready: note: service secret:HOOK: the address in HOOK doesn't answer (HTTP 000); the steps run without it"
  refute_output --partial s3cr3t
}

# bats test_tags=issue:49
@test "services: a service's secret that is missing fails once; one not listed fails; an address that isn't a URL is noted" {
  plugin '{"secrets": {"HOOK": ""}, "services": [{"secret": "HOOK"}]}'
  assert_failure 1
  assert_line 'ready: note: service secret:HOOK: not checked, as its secret, HOOK, is missing (above)'
  assert_line "ready: test doesn't run: 1 of its needs missing: secret HOOK"
  [[ ! -s ${FAKE_CURL_LOG} ]]
  unset PLUGIN_SERVICES PLUGIN_SECRETS
  plugin '{"services": [{"secret": "HOOK"}]}'
  assert_failure 1
  assert_line "ready: MISSING service secret:HOOK: its address's secret, HOOK, isn't under the ready step's secrets. To fix it: Add HOOK under the ready step's secrets, with its from_secret."
  unset PLUGIN_SERVICES PLUGIN_SECRETS
  plugin '{"secrets": {"PROXY": "proxy.internal:3128"}, "services": [{"secret": "PROXY"}]}'
  assert_success
  assert_line "ready: note: service secret:PROXY: not checked: the address in PROXY isn't an http or https URL, so ready can't ask it"
  refute_output --partial proxy.internal
  [[ ! -s ${FAKE_CURL_LOG} ]]
}

# bats test_tags=issue:49
@test "services: explain shows a service by its secret's name, --json carries it, and the extension isn't handed it" {
  reaching notify '      extension: ./ext
      services: [{secret: ROCKETCHAT_WEBHOOK}]
      widgets: [w]
      secrets: {ROCKETCHAT_WEBHOOK: {from_secret: rocketchat_talk_webhook}}
      why: {secrets: {ROCKETCHAT_WEBHOOK: a.}, services: {"secret:ROCKETCHAT_WEBHOOK": The steps post the result to Rocket.Chat.}, widgets: {w: x}}'
  cat >"${WS}/ext" <<'X'
#!/usr/bin/env bash
case $1 in
  schema) echo '{"properties": {"widgets": {"type": "array"}}}' ;;
  explain) echo "handed $(jq -c .)" ;;
esac
X
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_line '    service secret:ROCKETCHAT_WEBHOOK: its address is in the secret ROCKETCHAT_WEBHOOK — The steps post the result to Rocket.Chat.'
  assert_line '    handed {"needs":{"widgets":["w"]},"hints":{}}'
  run bash -c '"$1" explain --json "$2" | jq -c "[.workflows[0].ready | .settings.services, (.needs[] | select(.path[0] == \"services\") | {need, path, why})]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_output '[[{"secret":"ROCKETCHAT_WEBHOOK"}],{"need":"services[\"secret:ROCKETCHAT_WEBHOOK\"]","path":["services","secret:ROCKETCHAT_WEBHOOK"],"why":"The steps post the result to Rocket.Chat."}]'
}

# cost_section [<readme>]: the README's section "What a run's work costs", to the next section.
cost_section() { sed -n "/^## What a run's work costs/,/^## /p" "${1:-${NAQSHA_ROOT}/README.md}" | sed '$d'; }

# cost_settings [<readme>]: each setting the section's table names, a line each, as written.
cost_settings() {
  cost_section "$@" | grep '^| ' | grep -v '^| Kind of cost \|^| ---' | awk -F'|' '{print $3}' \
    | grep -o '`[^`]*`' | tr -d '`'
}

# not_in_schema: each setting path on stdin (`<name>` for a key the project chooses) that the
# schema naqsha prints has no place for, a line each.
not_in_schema() {
  local schema path
  schema=$("${NQ}" schema)
  while IFS= read -r path; do
    jq -e --arg path "${path}" '. as $root
      | def deref: if type == "object" and has("$ref") then . as $n | $root | getpath($n["$ref"] | ltrimstr("#/") | split("/")) else null end;
        def step($k): if type != "object" then null
          elif $k == "<name>" then .additionalProperties
          else (.properties[$k]? // (deref | .properties[$k]?)) end;
        reduce ($path | split(".")[]) as $k ($root; if . == null then null else step($k) end)
      | type == "object"' <<<"${schema}" >/dev/null || printf '%s\n' "${path}"
  done
}

# bats test_tags=issue:79
@test "costs: the README's table has a row for each of the eight kinds of cost" {
  run bash -c 'grep "^| " | grep -v "^| Kind of cost \|^| ---" | cut -d"|" -f2 | sed "s/^ *//;s/ *$//"' < <(cost_section)
  assert_output 'Getting the repo
Getting programs and images
Starting things
How much a check covers
When a check runs
Reusing results
Moving work to another machine
Skipping work nothing needs'
}

# bats test_tags=issue:79
@test "costs: each setting the table names is one the schema has, and one it doesn't have is named" {
  run cost_settings
  assert_success
  assert_line 'programs.<name>.from'
  assert_line 'checks.<name>.files'
  run not_in_schema < <(cost_settings)
  assert_output ''
  # A setting the schema doesn't have is named.
  run not_in_schema < <(printf '%s\n' 'programs.<name>.from' 'checks.<name>.costs' 'checks.<name>.reuses')
  assert_output 'checks.<name>.costs'
}

# bats test_tags=issue:79
@test "costs: each row links each setting to its section, and each link is a heading of the README" {
  local row anchor anchors
  while IFS= read -r row; do
    [[ $(grep -o '\[`[^`]*`\](#[^)]*)' <<<"${row}" | wc -l) -eq $(grep -o '`[^`]*`' <<<"$(cut -d'|' -f3 <<<"${row}")" | wc -l) ]] \
      || fail "a setting in this row has no link to its section: ${row}"
  done < <(cost_section | grep '^| ' | grep -v '^| Kind of cost \|^| ---')
  anchors=$(grep '^#\{1,6\} ' "${NAQSHA_ROOT}/README.md" | sed 's/^#* //' | tr '[:upper:]' '[:lower:]' | tr -d '`' | sed 's/[^a-z0-9 _-]//g; s/ /-/g')
  while IFS= read -r anchor; do
    grep -qxF "${anchor}" <<<"${anchors}" || fail "the link #${anchor} is no heading of the README"
  done < <(cost_section | grep -o '](#[^)]*)' | sed 's/^](#//; s/)$//')
}

# bats test_tags=issue:79
@test "costs: the same work said two ways passes lint as written, each example on its own" {
  local n
  for n in 1 2 3; do
    rm -rf "${WS}/.woodpecker"
    mkdir -p "${WS}/.woodpecker"
    cost_section | awk -v n="${n}" '/^```yaml/ { i++; on = 1; next } /^```/ { on = 0 } on && i == n' >"${WS}/.woodpecker/lint.yml"
    grep -q '^      does: ' "${WS}/.woodpecker/lint.yml" || fail "no example ${n} in the section"
    run "${NQ}" lint "${WS}/.woodpecker"
    assert_success
    assert_output --partial 'naqsha lint: 1 ready steps, all as the schema says'
  done
}

# cost_flows: two workflows that do the same lint in different ways. lint gets ShellCheck from
# its step's image, on each pull request, and checks the changed files; full downloads it, at a
# pin, and checks every file once, in the merge queue, reusing no results.
cost_flows() {
  mkdir -p "${WS}/.woodpecker"
  cat >"${WS}/.woodpecker/lint.yml" <<'YAML'
steps:
  - name: ready
    image: naqsha
    settings:
      does: Finds mistakes in the shell scripts a change touched.
      stage: pull-request
      images: [koalaman/shellcheck-alpine:v0.10.0]
      programs:
        shellcheck: {from: "image:koalaman/shellcheck-alpine:v0.10.0"}
      checks:
        shellcheck: {does: Finds mistakes in shell scripts., step: lint, tool: shellcheck, files: changed}
      leaves: []
      why:
        images: {"koalaman/shellcheck-alpine:v0.10.0": The lint step starts from ShellCheck's image.}
        programs: {shellcheck: The lint step runs ShellCheck.}
  - name: lint
    image: koalaman/shellcheck-alpine:v0.10.0
    commands: [shellcheck ci/*.sh]
YAML
  cat >"${WS}/.woodpecker/full.yml" <<'YAML'
steps:
  - name: ready
    image: naqsha
    settings:
      does: Checks every shell script once, in the merge queue.
      stage: merge-queue
      programs:
        shellcheck: {from: "https://example.test/shellcheck.tar.xz", pin: .woodpecker/full.yml}
      checks:
        shellcheck: {does: Finds mistakes in shell scripts., step: lint, tool: shellcheck, files: every, reuses: none}
      leaves: []
      why:
        programs: {shellcheck: The lint step runs ShellCheck.}
  - name: lint
    image: alpine:3.20
    commands: [./shellcheck ci/*.sh]
YAML
}

# bats test_tags=issue:107
@test "costs: each setting the README's cost table names has a note in the same kind, and each value of its enum one too" {
  local row kind settings
  cost_flows
  run "${NQ}" explain --costs --json "${WS}/.woodpecker"
  assert_success
  local view="${output}"
  while IFS= read -r row; do
    kind=$(cut -d'|' -f2 <<<"${row}" | sed 's/^ *//; s/ *$//')
    settings=$(cut -d'|' -f3 <<<"${row}" | grep -o '`[^`]*`' | tr -d '`' | LC_ALL=C sort -u)
    run jq -r --arg k "${kind}" '.kinds[] | select(.kind == $k) | [.notes[].setting] | unique[]' <<<"${view}"
    assert_success
    assert_output "${settings}"
  done < <(cost_section | grep '^| ' | grep -v '^| Kind of cost \|^| ---')
  # Each value a setting's enum allows has a note.
  run bash -c '"$1" schema | jq -c "[.properties.trigger.enum, .properties.clone.properties.history.enum,
      .\"\$defs\".needs.properties.history.enum, .properties.makes.properties.caches.additionalProperties.properties[\"cleaned-by\"].enum,
      .properties.moves.additionalProperties.items.properties.sends.enum]"' _ "${NQ}"
  assert_success
  local enums="${output}"
  run jq -c --argjson e "${enums}" '[.kinds[].notes[]] as $n
    | def vals($s): [$n[] | select(.setting == $s) | .value];
      [($e[0] - vals("trigger")), ($e[1] - vals("clone")), ($e[2] - vals("history")),
       ($e[3] - vals("makes.caches.<name>.cleaned-by")), ($e[4] - vals("moves.<name>"))]' <<<"${view}"
  assert_output '[[],[],[],[],[]]'
}

# bats test_tags=issue:107
@test "costs: explain prints each cost's note under its line, indented, and --json carries them under costs" {
  cost_flows
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_success
  assert_output --partial "    program shellcheck: from the image koalaman/shellcheck-alpine:v0.10.0, no pin — The lint step runs ShellCheck.
      Getting programs and images: from the step's image, so no download while the step runs
      Getting programs and images: no pin, so its version can change from one run to the next"
  assert_output --partial "    image koalaman/shellcheck-alpine:v0.10.0 — The lint step starts from ShellCheck's image.
      Getting programs and images: pulled before its step starts, unless the machine has it already"
  assert_output --partial "  stage: pull-request
    When a check runs: runs on each pull request"
  assert_line '    How much a check covers: gets only the files a change touched'
  assert_line '    Getting the repo: starts from nothing, so it fetches the repo each run'
  assert_line '    Getting the repo: gets one commit, and fetches each file only when it is read'
  assert_line '      Getting programs and images: downloaded while the step runs, each run'
  assert_line '      Getting programs and images: pinned, so its version changes only when its pin does'
  assert_line '    When a check runs: runs once in the merge queue, before a merge'
  assert_line '    How much a check covers: gets every file, each run'
  assert_line '    Reusing results: always runs, reusing no results'
  run "${NQ}" explain --json "${WS}/.woodpecker"
  assert_success
  local map="${output}"
  # A need carries the notes of its line.
  run jq -c '.workflows[] | select(.workflow == "lint") | .ready.needs[] | select(.need == "programs.shellcheck") | .costs | map([.kind, .setting, .value, .subject])' <<<"${map}"
  assert_output '[["Getting programs and images","programs.<name>.from","image","program shellcheck"],["Getting programs and images","programs.<name>.pin","none","program shellcheck"]]'
  # The workflow carries every note, with where its setting is.
  run jq -c '.workflows[] | select(.workflow == "full") | [.costs[] | [.path, .value]]' <<<"${map}"
  assert_output '[[["clone"],"nothing"],[["clone"],"partial"],[["programs","shellcheck","from"],"url"],[["programs","shellcheck","pin"],"pinned"],[["stage"],"merge-queue"],[["checks","shellcheck","files"],"every"],[["checks","shellcheck","reuses"],"none"]]'
  run jq -c '.workflows[] | select(.workflow == "full") | .costs[] | select(.value == "url") | .note' <<<"${map}"
  assert_output '"downloaded while the step runs, each run"'
}

# bats test_tags=issue:107
@test "costs: explain --costs prints the eight kinds in the README's order, a row per workflow or check, and says nothing where the map is silent" {
  cost_flows
  run "${NQ}" explain --costs "${WS}/.woodpecker"
  assert_success
  assert_line '  lint: image koalaman/shellcheck-alpine:v0.10.0: pulled before its step starts, unless the machine has it already; program shellcheck: from the step'"'"'s image, so no download while the step runs; program shellcheck: no pin, so its version can change from one run to the next'
  assert_line '  full: program shellcheck: downloaded while the step runs, each run; program shellcheck: pinned, so its version changes only when its pin does'
  assert_line '  lint: clone: starts from nothing, so it fetches the repo each run; clone: gets one commit, and fetches each file only when it is read'
  assert_line '  lint check shellcheck: gets only the files a change touched'
  assert_line '  full check shellcheck: gets every file, each run'
  assert_line '  full: stage merge-queue: runs once in the merge queue, before a merge'
  assert_line '  lint: stage pull-request: runs on each pull request'
  assert_line '  full check shellcheck: always runs, reusing no results'
  assert_line '  lint check shellcheck: says nothing'
  assert_line '  lint: says nothing'
  # The parts, in the README's order.
  run bash -c 'grep "^| " | grep -v "^| Kind of cost \|^| ---" | cut -d"|" -f2 | sed "s/^ *//;s/ *$//;s/$/:/"' < <(cost_section)
  local kinds="${output}"
  run bash -c '"$1" explain --costs "$2" | grep -v "^ \|^$"' _ "${NQ}" "${WS}/.woodpecker"
  assert_output "${kinds}"
  # Starting things has a row per workflow, each saying nothing; How much a check covers, one per check.
  run bash -c '"$1" explain --costs "$2" | sed -n "/^Starting things:/,/^$/p"' _ "${NQ}" "${WS}/.woodpecker"
  assert_output 'Starting things:
  full: says nothing
  lint: says nothing'
  run bash -c '"$1" explain --costs "$2" | sed -n "/^How much a check covers:/,/^$/p" | grep -c "^  "' _ "${NQ}" "${WS}/.woodpecker"
  assert_output 2
}

# bats test_tags=issue:107
@test "costs: explain --costs --json prints the same as one object: the kinds, their notes and their rows" {
  cost_flows
  run "${NQ}" explain --costs --json "${WS}/.woodpecker"
  assert_success
  local view="${output}"
  run jq -r '.kinds[].kind' <<<"${view}"
  assert_output 'Getting the repo
Getting programs and images
Starting things
How much a check covers
When a check runs
Reusing results
Moving work to another machine
Skipping work nothing needs'
  run jq -c '.unreadable, (.kinds[] | select(.kind == "How much a check covers") | .rows | map([.workflow, .check, (.costs | map(.value))]))' <<<"${view}"
  assert_output '[]
[["full","shellcheck",["every"]],["lint","shellcheck",["changed"]]]'
  run jq -c '.kinds[] | select(.kind == "Starting things") | .rows' <<<"${view}"
  assert_output '[{"workflow":"full","costs":[]},{"workflow":"lint","costs":[]}]'
  run jq -c '.kinds[] | select(.kind == "Getting programs and images") | .rows[] | select(.workflow == "lint") | .costs | map(.note)' <<<"${view}"
  assert_output '["pulled before its step starts, unless the machine has it already","from the step'"'"'s image, so no download while the step runs","no pin, so its version can change from one run to the next"]'
}

# bats test_tags=issue:107
@test "costs: explain --costs maps this repo's own CI, and agents names it" {
  run "${NQ}" explain --costs "${NAQSHA_ROOT}/.woodpecker"
  assert_success
  assert_line 'Getting the repo:'
  assert_line --regexp '^  test: '
  run "${NQ}" agents
  assert_success
  assert_output --partial 'naqsha explain --costs'
}

# Woodpecker, as Neev's was on 2026-12-14 (1797220000), the day its workflows' labels changed
# from machine=mac to lanes: its agents offer only lane=<name>, and nine tasks of pipelines 5, 6,
# 10 and 14 (for pull requests 5252, 5250, 5263 and 5264, all closed) still carry machine=mac.
# Tasks of pipeline 20 carry lane=ci, which an agent offers. NAQSHA_NOW is <seconds> after that.
woodpecker() {
  local d="${BATS_TEST_TMPDIR}/wp" t created=1797220000
  mkdir -p "${d}"
  export WOODPECKER_SERVER=https://ci.example.test WOODPECKER_TOKEN=wp-token NAQSHA_NOW=$((created + ${1:-600}))
  jq -n '[{id: 1, name: "ci-1", platform: "linux/amd64", backend: "docker", custom_labels: {lane: "ci"}},
    {id: 2, name: "mac-1", platform: "darwin/arm64", backend: "local", custom_labels: {lane: "mac"}},
    {id: 3, name: "gate-1", platform: "linux/amd64", backend: "docker", custom_labels: {lane: "gate"}},
    {id: 4, name: "old-mac", platform: "darwin/arm64", custom_labels: {machine: "mac"}, no_schedule: true}]' >"${d}/agents"
  t() { jq -nc --arg id "$1" --arg name "$2" --argjson p "$3" --argjson l "$4" '{id: $id, name: $name, labels: $l, pipeline_id: $p, repo_id: 1}'; }
  local mac='{"machine": "mac", "repo": "o/neev"}' ci='{"lane": "ci", "repo": "o/neev"}'
  {
    t 1 lint 105 "${mac}"; t 2 test 105 "${mac}"; t 3 lint 106 "${mac}"; t 4 test 106 "${mac}"
    t 5 lint 110 "${mac}"; t 6 test 110 "${mac}"; t 7 lint 114 "${mac}"; t 8 test 114 "${mac}"
    t 9 ci-passed 114 "${mac}"; t 10 build 120 "${ci}"
  } | jq -sc '{pending: .[:8], waiting_on_deps: .[8:], running: [], stats: {pending_count: 9, running_count: 0, worker_count: 48}}' >"${d}/queue"
  jq -n --argjson c "${created}" '[{id: 120, number: 20, event: "push", ref: "refs/heads/main", status: "pending", created: $c},
    {id: 114, number: 14, event: "pull_request", ref: "refs/pull/5264/head", status: "failure", created: $c},
    {id: 110, number: 10, event: "pull_request", ref: "refs/pull/5263/head", status: "running", created: $c},
    {id: 106, number: 6, event: "pull_request", ref: "refs/pull/5250/head", status: "running", created: $c},
    {id: 105, number: 5, event: "pull_request", ref: "refs/pull/5252/head", status: "running", created: $c}]' >"${d}/pipelines"
  echo '[]' >"${d}/none"
  echo '{"id": 1, "full_name": "o/neev", "forge_url": "https://github.com/o/neev"}' >"${d}/repo"
  echo '{"state": "closed"}' >"${d}/closed"
  printf '%s\t%s\t%s\n' \
    'POST https://ci.example.test/api/repos/1/pipelines/*/cancel' 200 "${d}/none" \
    'https://ci.example.test/api/agents*' 200 "${d}/agents" \
    'https://ci.example.test/api/queue/info' 200 "${d}/queue" \
    'https://ci.example.test/api/repos/1' 200 "${d}/repo" \
    'https://ci.example.test/api/repos/1/pipelines?page=1&*' 200 "${d}/pipelines" \
    'https://ci.example.test/api/repos/1/pipelines?page=*' 200 "${d}/none" \
    'https://api.github.com/repos/o/neev/pulls/*' 200 "${d}/closed" >>"${FAKE_CURL_RULES}"
}

# ready_workflow <labels>: a workflow test with those labels (YAML), and a ready step lint passes.
ready_workflow() {
  workflow test "labels: $1
steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      leaves: []
  - name: test
    image: bash
    commands: [make test]"
}

# bats test_tags=issue:70
@test "lint --agents fails on a workflow whose labels no agent offers, naming the label and the agents closest" {
  woodpecker
  ready_workflow '{machine: mac}'
  run "${NQ}" lint --agents "${WS}/.woodpecker"
  assert_failure
  assert_output --partial "test.yml: no agent Woodpecker has can take its tasks, so they would wait in the queue for ever: no agent offers machine=mac (closest: ci-1, which lacks machine=mac (its own labels: lane=ci); mac-1, which lacks machine=mac (its own labels: lane=mac)"
  # An agent that takes no tasks (no_schedule) can't take them either.
  refute_output --partial old-mac
  run grep -c 'GET https://ci.example.test/api/agents.* auth=Bearer wp-token' "${FAKE_CURL_LOG}"
  assert_output 1
}

# bats test_tags=issue:70
@test "lint --agents passes a workflow an agent can take, its platform too" {
  woodpecker
  ready_workflow '{lane: mac, platform: darwin/arm64}'
  run "${NQ}" lint --agents "${WS}/.woodpecker"
  assert_success
  assert_output --partial 'naqsha lint: 1 ready steps, all as the schema says'
}

# bats test_tags=issue:70
@test "lint --agents fails on labels no one agent offers all of" {
  woodpecker
  ready_workflow '{lane: mac, platform: linux/amd64}'
  run "${NQ}" lint --agents "${WS}/.woodpecker"
  assert_failure
  assert_output --partial 'no one agent offers all of lane=mac, platform=linux/amd64'
}

# bats test_tags=issue:70
@test "lint without --agents doesn't ask Woodpecker" {
  woodpecker
  ready_workflow '{machine: mac}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  refute [ -s "${FAKE_CURL_LOG}" ]
}

# bats test_tags=issue:70
@test "queue reports Neev's leftover pipelines 5, 6, 10 and 14 on the day the labels changed, and exits 1" {
  woodpecker 600
  run "${NQ}" queue
  assert_failure 1
  assert_line --partial 'o/neev pipeline 5 (pull request #5252), task lint (labels: machine=mac, repo=o/neev): no agent can take it (closest: ci-1, which lacks machine=mac'
  assert_line --partial 'o/neev pipeline 6 (pull request #5250), task test (labels: machine=mac, repo=o/neev): no agent can take it'
  assert_line --partial 'o/neev pipeline 10 (pull request #5263), task lint'
  # A task waiting for another (waiting_on_deps) is one too.
  assert_line --partial 'o/neev pipeline 14 (pull request #5264), task ci-passed'
  # Ten minutes is not past the hour, and an agent can take pipeline 20's task.
  refute_output --partial 'has waited'
  refute_output --partial 'pipeline 20'
  for n in 5 6 10 14; do
    assert_line --partial "o/neev pipeline ${n}: pull request #"
    assert_line --partial "is closed, so cancel it: woodpecker-cli pipeline stop o/neev ${n}"
  done
  assert_line 'naqsha queue: 9 tasks stuck in the queue'
}

# bats test_tags=issue:70
@test "queue reports a task an agent can take once it has waited past --older" {
  woodpecker 7200
  run "${NQ}" queue --older 3600
  assert_failure 1
  assert_line 'o/neev pipeline 20, task build (labels: lane=ci, repo=o/neev): it has waited 2h 0m, longer than 1h 0m'
  assert_line 'naqsha queue: 10 tasks stuck in the queue'
  run "${NQ}" queue --older 10000
  assert_failure 1
  refute_output --partial 'pipeline 20'
}

# bats test_tags=issue:70
@test "queue passes when each waiting task is one an agent can take, none past the time" {
  woodpecker 600
  jq '.pending |= map(select(.pipeline_id == 120)) | .waiting_on_deps = [] | .pending += [{id: "10", name: "build", labels: {lane: "ci", repo: "o/neev"}, pipeline_id: 120, repo_id: 1}]' \
    "${BATS_TEST_TMPDIR}/wp/queue" >"${BATS_TEST_TMPDIR}/wp/q" && mv "${BATS_TEST_TMPDIR}/wp/q" "${BATS_TEST_TMPDIR}/wp/queue"
  run "${NQ}" queue
  assert_success
  assert_output 'naqsha queue: 1 tasks waiting, each one an agent can take, none past 1h 0m'
}

# bats test_tags=issue:70
@test "queue --fix cancels each pipeline of a closed pull request no agent can take, and exits 0 when that was all" {
  woodpecker 600
  run "${NQ}" queue --fix
  assert_success
  for n in 5 6 10 14; do
    assert_line "o/neev pipeline ${n}: cancelled, as pull request #$(jq -r --argjson n "${n}" '.[] | select(.number == $n) | .ref | split("/")[2]' "${BATS_TEST_TMPDIR}/wp/pipelines") is closed"
  done
  # The cancelled pipelines' tasks no longer count; pipeline 20's task is left.
  assert_line 'naqsha queue: 1 tasks waiting, each one an agent can take, none past 1h 0m'
  run grep -c '^POST https://ci.example.test/api/repos/1/pipelines/[0-9]*/cancel auth=Bearer wp-token' "${FAKE_CURL_LOG}"
  assert_output 4
}

# bats test_tags=issue:70
@test "queue leaves a pipeline of an open pull request, and exits 1" {
  woodpecker 600
  echo '{"state": "open"}' >"${BATS_TEST_TMPDIR}/wp/closed"
  run "${NQ}" queue --fix
  assert_failure 1
  refute_output --partial 'cancel'
  run grep -c '^POST' "${FAKE_CURL_LOG}"
  assert_output 0
}

# bats test_tags=issue:70
@test "queue without Woodpecker's address and token fails, saying which it needs" {
  unset WOODPECKER_SERVER WOODPECKER_TOKEN
  run "${NQ}" queue
  assert_failure
  assert_output --partial 'set WOODPECKER_SERVER and WOODPECKER_TOKEN'
}

# bats test_tags=issue:51
@test "generated CI: lint and explain map a folder of the pipelines a program writes, as the README's example" {
  local dir="${WS}/ci/generated"
  mkdir -p "${dir}"
  : >"${WS}/Makefile"
  sed -n '/^## CI a program writes/,/^## /p' "${NAQSHA_ROOT}/README.md" | sed -n '/^```yaml/,/^```/p' | sed '1d;$d' >"${dir}/pull_request.yml"
  grep -q '^      does: ' "${dir}/pull_request.yml" || fail "no example in the section"
  run "${NQ}" lint --strict "${dir}"
  assert_success
  assert_output 'naqsha lint: 1 ready steps, all as the schema says'
  run "${NQ}" explain --json "${dir}"
  assert_success
  run jq -r '.workflows[0].ready.does' <<<"${output}"
  assert_output 'Builds the project and runs its unit tests.'
}

# shellchecked <name> <from>: a workflow whose lint step runs ShellCheck from <from>.
shellchecked() {
  workflow "$1" "steps:
  - name: ready
    image: naqsha
    settings:
      does: Lints the shell scripts.
      leaves: []
      programs: {shellcheck: {from: \"$2\", pin: .bazelrc, steps: [lint]}}
      why: {programs: {shellcheck: the lint step runs it.}}
  - {name: lint, image: bash, commands: [make lint]}"
}

# every_file <exceptions>: a workflow on pull requests whose check gets every file, with those
# exceptions (none when empty).
every_file() {
  workflow full "steps:
  - name: ready
    image: naqsha
    settings:
      does: Lints every shell script.
      stage: pull-request
      leaves: []
      programs: {shellcheck: ${TOOLS_IMAGE}}
      checks: {sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: every}}
${1:+      exceptions: $1$'\n'}      why: {programs: {shellcheck: a check runs it.}}
  - {name: lint, image: bash, commands: [make lint]}"
}

# bats test_tags=issue:108
@test "practices: a program downloaded where another workflow's image holds it is a break, naming both sides and the setting to change" {
  shellchecked a 'https://example.test/shellcheck.tgz'
  shellchecked b 'image:koalaman/shellcheck-alpine:v0.10.0'
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_failure 1
  assert_line 'practice programs-from-an-image (Getting programs and images; from naqsha): A program that an image on the maps holds comes from that image, not from a download while the steps run.'
  assert_line '  keeps: b'
  assert_line '  breaks: a, step lint: program shellcheck is downloaded from https://example.test/shellcheck.tgz while the steps run; where b, step lint: gets shellcheck from the image koalaman/shellcheck-alpine:v0.10.0. To change: programs.shellcheck.from: image:koalaman/shellcheck-alpine:v0.10.0, with the step started from that image'
  assert_line --regexp "^naqsha practices: 7 practices; 1 to change, 0 excused, [0-9]+ can't be judged$"
  # --json carries the same.
  run bash -c '"$1" practices "$2" --json | jq -c ".practices[] | select(.name == \"programs-from-an-image\")
    | [.cost, .from, [.keeps[].workflow], (.breaks[] | [.workflow, .step, .file, .what, .like.workflow, .like.step, .like.what, .change]), .excused]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_output '["Getting programs and images","naqsha",["b"],["a","lint",".woodpecker/a.yml","program shellcheck is downloaded from https://example.test/shellcheck.tgz while the steps run","b","lint","gets shellcheck from the image koalaman/shellcheck-alpine:v0.10.0","programs.shellcheck.from: image:koalaman/shellcheck-alpine:v0.10.0, with the step started from that image"],[]]'
  # With no image that holds it, the download keeps it; an image a workflow makes, which holds it,
  # counts too.
  rm "${WS}/.woodpecker/b.yml"
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_line '  keeps: a'
  workflow img 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the steps image.
      leaves: []
      makes: {images: {steps: {build: ci/steps/Dockerfile, holds: {shellcheck: .bazelrc}}}}
  - {name: build, image: bash, commands: [make image]}'
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_failure 1
  assert_line '  breaks: a, step lint: program shellcheck is downloaded from https://example.test/shellcheck.tgz while the steps run; where img: gets shellcheck from the image steps. To change: programs.shellcheck.from: image:steps, with the step started from that image'
}

# bats test_tags=issue:108
@test "practices: every file on a pull request where a check of the same tool gets the changed ones is a break; an exception with its reason excuses it, in practices and lint" {
  checked lint pull-request '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed, again: The full check runs too.}}' "{shellcheck: ${TOOLS_IMAGE}}"
  every_file
  local said='  breaks: full, step lint: check sh gets every file on a pull request; where lint, step lint: check sh of the same tool, shellcheck, gets the changed files. To change: checks.sh.files: changed, with when.every-files-when for the files that change what it finds'
  local warned="full.yml: warning: it breaks the practice changed-files-on-a-pull-request: check sh gets every file on a pull request; where lint, step lint: check sh of the same tool, shellcheck, gets the changed files: change checks.sh.files: changed, with when.every-files-when for the files that change what it finds, or say under exceptions why it breaks it"
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_failure 1
  assert_line 'practice changed-files-on-a-pull-request (How much a check covers; from naqsha): A check on a pull request gets the changed files, where a check of the same tool does.'
  assert_line '  keeps: lint'
  assert_line "${said}"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_line "${warned}"
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_failure 1
  assert_line "${warned}"
  # Its exception, with its reason: excused, and no warning.
  every_file '{changed-files-on-a-pull-request: "One file can break another, so it checks them all."}'
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_success
  assert_line '  excused: full, step lint: check sh gets every file on a pull request — One file can break another, so it checks them all.'
  refute_line "${said}"
  assert_line --regexp "^naqsha practices: 7 practices; 0 to change, 1 excused, [0-9]+ can't be judged$"
  run bash -c '"$1" practices "$2" --json | jq -c ".practices[] | select(.name == \"changed-files-on-a-pull-request\") | [.breaks, [.excused[] | [.workflow, .reason]]]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_output '[[],[["full","One file can break another, so it checks them all."]]]'
  run "${NQ}" lint --strict "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 2 ready steps, all as the schema says'
  run "${NQ}" explain "${WS}/.woodpecker"
  assert_line '  breaks the practice changed-files-on-a-pull-request on purpose — One file can break another, so it checks them all.'
}

# bats test_tags=issue:108
@test "practices: lint fails on an exception with no reason and on one that names no practice; the plugin takes exceptions and checks nothing of them" {
  checked lint pull-request '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed, again: The full check runs too.}}' "{shellcheck: ${TOOLS_IMAGE}}"
  every_file '{changed-files-on-a-pull-request: ""}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "full.yml: its ready step's exception for the practice changed-files-on-a-pull-request has no reason: say why the workflow breaks it, in a plain sentence"
  # With no reason, it excuses nothing.
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_failure 1
  assert_line --partial '  breaks: full, step lint: check sh gets every file'
  every_file '{changed-files-on-a-pull-request: ~}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "full.yml: its ready step's exception for the practice changed-files-on-a-pull-request has no reason: say why the workflow breaks it, in a plain sentence"
  every_file '{no-such-practice: It is a choice.}'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_failure 1
  assert_line "full.yml: its ready step's exceptions name no-such-practice, which is no practice naqsha practices knows: fix the name, or take it off"
  plugin '{"does": "Lints.", "exceptions": {"started-once": "Each step runs on its own machine."}}'
  assert_success
  assert_line 'ready: test has all it needs'
}

# bats test_tags=issue:108
@test "practices: a check after the merge that runs a tool again on files a pull request passed is a break, unless its again says why" {
  local p="{shellcheck: ${TOOLS_IMAGE}}"
  checked pr pull-request '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed}}' "${p}"
  checked main after-merge '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: every}}' "${p}"
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_failure 1
  assert_line '  breaks: main, step lint: check sh runs shellcheck again after the merge, on files a pull request already passed; where pr, step lint: check sh passed the changed files on the pull request. To change: take check sh off after-merge (its stage), or say under checks.sh.again why it runs again'
  checked main after-merge '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: every, again: Two merges can each pass alone and break together.}}' "${p}"
  run bash -c '"$1" practices "$2" --json | jq -c ".practices[] | select(.name == \"passed-files-not-checked-again\") | [[.keeps[].workflow], .breaks]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_output '[["main"],[]]'
}

# bats test_tags=issue:108
@test "practices: a clone that says Git LFS in a repo with no LFS files is a break; with LFS files it keeps it; by the git plugin's default alone it can't be judged" {
  local flow
  for flow in big:true small:false; do
    workflow "${flow%%:*}" "clone:
  - name: git
    image: woodpeckerci/plugin-git:2.6
    settings: {lfs: ${flow#*:}}
steps:
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: []}
  - {name: a, image: bash, commands: [echo a]}"
  done
  workflow plain 'steps:
  - name: ready
    image: naqsha
    settings: {does: Runs it., leaves: []}
  - {name: a, image: bash, commands: [echo a]}'
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_failure 1
  assert_line 'practice git-lfs-only-with-lfs-files (Getting the repo; from naqsha): A clone runs Git LFS only in a repo that keeps files in it.'
  assert_line '  keeps: small'
  assert_line '  breaks: big: its clone runs Git LFS, and the repo keeps no file in it; where small: clones with no Git LFS. To change: lfs: false in its clone: block'
  assert_line "  can't judge: plain: its clone runs Git LFS: only by the default of the git plugin, as its clone: block does not set lfs"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_line 'big.yml: warning: it breaks the practice git-lfs-only-with-lfs-files: its clone runs Git LFS, and the repo keeps no file in it; where small: clones with no Git LFS: change lfs: false in its clone: block, or say under exceptions why it breaks it'
  refute_line --partial 'plain.yml: warning'
  run bash -c '"$1" explain --json "$2" | jq -c "[.repo, .lfs_files, [.workflows[] | [.workflow, .clone_defaults]]]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_output '[null,false,[["big",["history","submodules","merged"]],["plain",["history","lfs","submodules","merged"]],["small",["history","submodules","merged"]]]]'
  # A repo that keeps files in LFS.
  printf '*.psd filter=lfs diff=lfs merge=lfs -text\n' >"${WS}/.gitattributes"
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_line '  keeps: big; plain; small'
  run bash -c '"$1" explain --json "$2" | jq -c .lfs_files' _ "${NQ}" "${WS}/.woodpecker"
  assert_output 'true'
}

# bats test_tags=issue:108
@test "practices: a program several steps start, which another workflow starts once a run, is a break" {
  workflow build 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds and tests.
      leaves: []
      programs: {bazel: {from: checkout, steps: [build, test]}}
      why: {programs: {bazel: the steps run it.}}
  - {name: build, image: bash, commands: [make build]}
  - {name: test, image: bash, commands: [make test]}'
  workflow lint 'steps:
  - name: ready
    image: naqsha
    settings:
      does: Lints.
      leaves: []
      programs: {bazel: {from: checkout, steps: [lint]}}
      once: [bazel]
      why: {programs: {bazel: the lint step runs it.}, once: {bazel: Bazel takes a minute to start.}}
  - {name: lint, image: bash, commands: [make lint]}'
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_failure 1
  assert_line 'practice started-once (Starting things; from naqsha): A program that another workflow starts once a run is not started by each of several steps.'
  assert_line '  keeps: lint'
  assert_line '  breaks: build, step build: program bazel is started by each of the steps build, test; where lint: starts bazel once a run. To change: once: [bazel], with one step running the checks that need it'
}

# bats test_tags=issue:108
@test "practices: across two maps, one a file explain --json wrote, a break names each side's repo" {
  git -C "${WS}" remote add origin git@github.com:owner/repo-a.git
  shellchecked lint 'image:koalaman/shellcheck-alpine:v0.10.0'
  "${NQ}" explain --json "${WS}/.woodpecker" >"${BATS_TEST_TMPDIR}/a.json"
  local b="${BATS_TEST_TMPDIR}/b"
  mkdir -p "${b}/.woodpecker"
  git -C "${b}" init -q
  git -C "${b}" remote add origin https://github.com/owner/repo-b.git
  rm -r "${WS}/.woodpecker"
  shellchecked lint 'https://example.test/shellcheck.tgz'
  mv "${WS}/.woodpecker/lint.yml" "${b}/.woodpecker/lint.yml"
  run "${NQ}" practices "${BATS_TEST_TMPDIR}/a.json" "${b}/.woodpecker"
  assert_failure 1
  assert_line '  keeps: owner/repo-a lint'
  assert_line '  breaks: owner/repo-b lint, step lint: program shellcheck is downloaded from https://example.test/shellcheck.tgz while the steps run; where owner/repo-a lint, step lint: gets shellcheck from the image koalaman/shellcheck-alpine:v0.10.0. To change: programs.shellcheck.from: image:koalaman/shellcheck-alpine:v0.10.0, with the step started from that image'
  run bash -c '"$1" practices "$2" "$3" --json | jq -c ".repos, (.practices[] | select(.name == \"programs-from-an-image\") | .breaks[] | [.repo, .like.repo])"' _ "${NQ}" "${BATS_TEST_TMPDIR}/a.json" "${b}/.woodpecker"
  assert_output '["owner/repo-a","owner/repo-b"]
["owner/repo-b","owner/repo-a"]'
  # Something that is no map is refused.
  printf '{"not": "a map"}' >"${BATS_TEST_TMPDIR}/odd.json"
  run "${NQ}" practices "${BATS_TEST_TMPDIR}/odd.json"
  assert_failure 2
  assert_output --partial "isn't a map"
}

# bats test_tags=issue:108
@test "ran: a ran line can say its time, cache result and result, and the old form reads as before" {
  mkdir -p "${WS}/.naqsha"
  printf '%s' '{"checks": {"sh": {"does": "Finds mistakes.", "step": "lint", "tool": "shellcheck", "files": "changed"},
    "md": {"does": "Lints Markdown.", "step": "lint", "tool": "markdownlint", "files": "changed"},
    "unit": {"does": "Runs the tests.", "step": "lint", "tool": "go test", "files": "reached"}}}' >"${WS}/.naqsha/settings.json"
  printf 'ran\tsh\t12 scripts\tseconds=40\tcache=miss\tresult=pass\nran\tmd\t3 files\nran\tunit\tresult=fail\tseconds=7.5\n' >"${BATS_TEST_TMPDIR}/ran.tsv"
  run "${NQ}" ran "${BATS_TEST_TMPDIR}/ran.tsv"
  assert_success
  assert_line 'naqsha ran: sh ran on 12 scripts (40 s, cache miss, result pass)'
  assert_line 'naqsha ran: md ran on 3 files'
  assert_line 'naqsha ran: unit ran (7.5 s, result fail)'
  assert_line --partial 'naqsha ran: what ran is what the map says: 3 ran, 0 skipped'
}

# bats test_tags=issue:108
@test "practices --ran: a slow check that seldom fails on each pull request, and a cache that misses on most runs, are breaks; with no report they can't be judged" {
  checked pr pull-request '{sh: {does: Finds shell mistakes., step: lint, tool: shellcheck, files: changed}, unit: {does: Runs the tests., step: lint, tool: go test, files: reached, reuses: test-results}}'
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_line "  can't judge: pr, step lint: check sh runs on each pull request: 0 runs say its time and result, and judging it takes 5"
  assert_line "  can't judge: pr, step lint: check unit reuses the cache test-results: 0 runs say whether it used a cached result, and judging it takes 5"
  # Reports in the old form say neither.
  local i args=()
  printf 'ran\tsh\nran\tunit\n' >"${BATS_TEST_TMPDIR}/old.tsv"
  run "${NQ}" practices "${WS}/.woodpecker" --ran "${BATS_TEST_TMPDIR}/old.tsv"
  assert_line "  can't judge: pr, step lint: check sh runs on each pull request: 0 runs say its time and result, and judging it takes 5"
  for i in 1 2 3 4 5; do
    printf 'ran\tsh\tseconds=40%s\tresult=pass\nran\tunit\tseconds=10\tcache=miss\tresult=fail\n' "${i}" >"${BATS_TEST_TMPDIR}/run-${i}.tsv"
    args+=(--ran "${BATS_TEST_TMPDIR}/run-${i}.tsv")
  done
  run "${NQ}" practices "${WS}/.woodpecker" "${args[@]}"
  assert_failure 1
  assert_line 'practice slow-checks-off-pull-requests (When a check runs; from naqsha): A slow check that seldom fails runs in the merge queue, not on each pull request.'
  assert_line '  breaks: pr, step lint: check sh takes 403 s (the median of 5 runs), failed in 0 of them, and runs on each pull request. To change: checks.sh.stage: merge-queue (with merge-queue in its workflow stage), so it runs once, before the merge'
  assert_line 'practice caches-that-hit (Reusing results; from naqsha): A check that reuses a cache finds a result in it on most runs.'
  assert_line '  breaks: pr, step lint: check unit found no result in the cache test-results in 5 of 5 runs. To change: makes.caches.test-results.key: fewer parts, ones that change less often than each run'
  # A fast check, or one that hits: kept. What counts as slow is a setting.
  NAQSHA_SLOW_SECONDS=500 run "${NQ}" practices "${WS}/.woodpecker" "${args[@]}"
  refute_line --partial 'breaks: pr, step lint: check sh'
  for i in 1 2 3 4 5; do
    printf 'ran\tunit\tcache=hit\n' >"${BATS_TEST_TMPDIR}/run-${i}.tsv"
  done
  run bash -c '"$1" practices "$2" "${@:3}" --json | jq -c ".practices[] | select(.name == \"caches-that-hit\") | [.keeps, .breaks]"' _ "${NQ}" "${WS}/.woodpecker" "${args[@]}"
  assert_output '[[{"repo":"'"${WS}"'/.woodpecker","workflow":"pr"}],[]]'
}

# bats test_tags=issue:108
@test "practices: an extension's practices word adds practices, held against the map like the rest; one without the word adds none" {
  cat >"${WS}/ext-practices" <<'EOF'
#!/usr/bin/env bash
case $1 in
  schema) echo '{"properties": {}}' ;;
  practices) cat <<'JSON'
[{"name": "bazel-config", "says": "A workflow that runs Bazel names its .bazelrc, where its cache flags are.", "cost": "Reusing results",
  "reads": ["programs.bazel", "configs.bazel"],
  "rule": ".maps[] | .repo as $r | .workflows[] | select(.ready.settings.programs.bazel != null) | {repo: $r, workflow, step: null, what: \"its steps run Bazel\", verdict: (if .ready.settings.configs.bazel then \"keeps\" else \"breaks\" end), like: null, change: \"configs.bazel: .bazelrc\"}"},
 {"name": "started-once", "says": "Taken by naqsha's own.", "cost": "Starting things", "rule": "empty"},
 {"name": "no rule"}]
JSON
    ;;
  *) exit 2 ;;
esac
EOF
  chmod +x "${WS}/ext-practices"
  local flow='steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds it.
      leaves: []
      extension: EXT
      programs: {bazel: {from: checkout}}
      why: {programs: {bazel: the build step runs it.}}
  - {name: build, image: bash, commands: [make build]}'
  workflow tools "${flow/EXT/./ext-practices}"
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_failure 1
  assert_line 'practice bazel-config (Reusing results; from ./ext-practices): A workflow that runs Bazel names its .bazelrc, where its cache flags are.'
  assert_line '  breaks: tools: its steps run Bazel. To change: configs.bazel: .bazelrc'
  assert_line 'practice started-once (Starting things; from naqsha): A program that another workflow starts once a run is not started by each of several steps.'
  refute_line --partial 'Taken by'
  assert_line --regexp "^naqsha practices: 8 practices; 1 to change, 0 excused, [0-9]+ can't be judged$"
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_line 'tools.yml: warning: it breaks the practice bazel-config: its steps run Bazel: change configs.bazel: .bazelrc, or say under exceptions why it breaks it'
  # An extension that doesn't know the word adds none, and the rest are as before.
  workflow tools "${flow/EXT/./ext}"
  run "${NQ}" practices "${WS}/.woodpecker"
  assert_success
  refute_line --partial 'bazel-config'
  assert_line --regexp "^naqsha practices: 7 practices; 0 to change, 0 excused, [0-9]+ can't be judged$"
}

# bats test_tags=issue:113
@test "jq 1.7.1: explain --json and practices give the same output as on the jq on PATH" {
  local old dir="${BATS_TEST_TMPDIR}/old-jq" args new_status new_output
  old=$(command -v jq-1.7.1) || skip "no jq-1.7.1 on PATH (tests/local-ci fetches it)"
  mkdir -p "${dir}"
  ln -s "${old}" "${dir}/jq"
  names_ext
  printf 'FROM x\n' >"${WS}/Dockerfile"
  names_flow tools '      services: [engine]
      images: [tools]
      only: main-changed
      takes: [browsers]
      programs: {jq: {from: "image:tools"}}
      makes: {images: {steps: {build: Dockerfile, builder: [native, dagger]}}}
      why: {services: {engine: the steps use it}, images: {tools: the steps use it},
        takes: {browsers: the steps use them}, programs: {jq: the steps run it}}'
  shellchecked a 'https://example.test/shellcheck.tgz'
  shellchecked b 'image:koalaman/shellcheck-alpine:v0.10.0'
  for args in 'explain --json' 'practices' 'practices --json'; do
    # ${args} is a command and its option: two words.
    run --separate-stderr "${NQ}" ${args} "${WS}/.woodpecker"
    new_status=${status} new_output=${output}
    assert [ -n "${new_output}" ]
    PATH="${dir}:${PATH}" run --separate-stderr "${NQ}" ${args} "${WS}/.woodpecker"
    assert_equal "${stderr}" ""
    assert_equal "${status}" "${new_status}"
    assert_equal "${output}" "${new_output}"
  done
}

# bats test_tags=issue:116
@test "explain --json says what each workflow and each step waits for, in every form of depends_on" {
  workflow line 'steps:
  - {name: ready, image: naqsha, settings: {does: x}}
  - {name: a, image: bash, commands: [a]}
  - {name: b, image: bash, commands: [b]}'
  workflow named 'depends_on: line
steps:
  - {name: ready, image: naqsha, settings: {does: x}}
  - {name: a, image: bash, commands: [a], depends_on: ready}
  - {name: b, image: bash, commands: [b], depends_on: [ready, a]}
  - {name: c, image: bash, commands: [c], depends_on: []}'
  workflow optional 'depends_on: [line, {name: named, optional: true}]
steps:
  - {name: a, image: bash, commands: [a], depends_on: []}
  - {name: b, image: bash, commands: [b]}'
  run bash -c '"$1" explain "$2" --json | jq -c ".workflows[] | [.workflow, .depends_on, (.step_links[] | [.step, .after])]"' _ "${NQ}" "${WS}/.woodpecker"
  assert_success
  assert_output '["line",[],["ready",[]],["a",["ready"]],["b",["a"]]]
["named",["line"],["ready",[]],["a",["ready"]],["b",["ready","a"]],["c",[]]]
["optional",["line","named"],["a",[]],["b",[]]]'
}

# bats test_tags=issue:116
@test "explain --mermaid draws the steps of the only workflow: its events, its needs by kind, and where a missing one stops it" {
  workflow test 'when: {event: [push, pull_request]}
steps:
  - name: ready
    image: naqsha
    settings:
      files: [a, b]
      secrets: {RAW: written-in-the-file}
  - {name: build, image: bash, commands: [a]}
  - {name: test, image: bash, commands: [b]}'
  run "${NQ}" explain "${WS}/.woodpecker" --mermaid
  assert_success
  assert_output 'flowchart LR
  start(["pull_request<br/>push"])
  needs[/"<b>needs</b><br/>files: 2<br/>secrets: 1"/]
  subgraph flow["test"]
    s0{{"ready"}}
    s1["build"]
    s2["test"]
  end
  start --> s0
  s0 --> s1
  s1 --> s2
  needs -.-> s0
  stop(["stops here"])
  s0 -. "a need is missing" .-> stop'
}

# bats test_tags=issue:116
@test "explain --mermaid --workflow draws side-by-side steps side by side, and a step's unknown name dashed" {
  workflow other 'steps: [{name: a, image: bash, commands: [a]}]'
  workflow w 'steps:
  - {name: ready, image: naqsha, settings: {does: x}}
  - {name: a, image: bash, commands: [a], depends_on: [ready]}
  - {name: b, image: bash, commands: [b], depends_on: [ready]}
  - {name: c, image: bash, commands: [c], depends_on: [a, b, nowhere]}'
  run "${NQ}" explain "${WS}/.woodpecker" --mermaid --workflow w
  assert_success
  assert_line '  start(["every event"])'
  assert_line '  start --> s0'
  assert_line '  s0 --> s1'
  assert_line '  s0 --> s2'
  assert_line '  s1 --> s3'
  assert_line '  s2 --> s3'
  assert_line '  x0["nowhere<br/><i>not in this workflow</i>"]:::gone'
  assert_line '  x0 --> s3'
  refute_line '  s1 --> s2'
  refute_line --partial 'needs'
}

# bats test_tags=issue:116
@test "explain --mermaid draws the workflows by the events that start them, and what each waits for" {
  local step='steps: [{name: a, image: bash, commands: [a]}]'
  workflow build "when: {event: push}
${step}"
  workflow deploy "when: [{event: push}]
depends_on: [build, {name: gone, optional: true}]
${step}"
  workflow lint "when: {event: push}
${step}"
  workflow nightly "when: {event: cron}
${step}"
  run "${NQ}" explain "${WS}/.woodpecker" --mermaid
  assert_success
  assert_output 'flowchart LR
  subgraph g0["starts on: cron"]
    l0["nightly"]
  end
  subgraph g1["starts on: push"]
    w0["build"]
    w1["deploy"]
    l1["lint"]
  end
  x0["gone<br/><i>not in this folder</i>"]:::gone
  w0 --> w1
  x0 --> w1
  classDef gone stroke-dasharray: 5 5'
}

# bats test_tags=issue:116
@test "explain --mermaid counts the links of a workflow with more than 8 one way, and draws 8" {
  local step='steps: [{name: a, image: bash, commands: [a]}]' i
  workflow base "${step}"
  for i in 1 2 3 4 5 6 7 8; do workflow "w${i}" "depends_on: [base]
${step}"; done
  run bash -c '"$1" explain "$2" --mermaid | grep -c -- "-->"' _ "${NQ}" "${WS}/.woodpecker"
  assert_output 8
  workflow all "depends_on: [w1, w2, w3, w4, w5, w6, w7, w8, base]
${step}"
  run "${NQ}" explain "${WS}/.woodpecker" --mermaid
  assert_success
  assert_line '    w1["base<br/><i>9 workflows wait for it</i>"]:::many'
  assert_line '    w0["all<br/><i>waits for 9 workflows</i>"]:::many'
  assert_line '    l0["w1<br/>w2<br/>w3<br/>w4<br/>w5<br/>w6<br/>w7<br/>w8"]'
  refute_output --partial '-->'
}

# bats test_tags=issue:116
@test "explain --mermaid: a name can't be read as Mermaid's own words or marks, and a secret's value is never in it" {
  workflow end 'steps:
  - {name: ready, image: naqsha, settings: {secrets: {RAW: written-in-the-file}}}
  - {name: end, image: bash, commands: [a]}
  - {name: '\''a "b" [c] <i>d</i> `e` #1; & \f'\'', image: bash, commands: [b]}'
  run "${NQ}" explain "${WS}/.woodpecker" --mermaid
  assert_success
  assert_line '  subgraph flow["end"]'
  assert_line '    s1["end"]'
  assert_line '    s2["a #34;b#34; [c] #60;i#62;d#60;/i#62; #96;e#96; #35;1; #38; #92;f"]'
  refute_output --partial written-in-the-file
}

# bats test_tags=issue:116
@test "explain --mermaid refuses the other forms and an unknown workflow, and exits 2 on a file it can't read" {
  local args
  workflow a 'steps: [{name: a, image: bash, commands: [a]}]'
  workflow b 'steps: [{name: a, image: bash, commands: [a]}]'
  for args in '--mermaid --json' '--mermaid --checks' '--mermaid --costs' '--workflow a' '--mermaid --workflow'; do
    # ${args} is a list of options: more than one word.
    run "${NQ}" explain "${WS}/.woodpecker" ${args}
    assert_failure 2
    assert_output --partial 'naqsha explain [<dir>] --mermaid [--workflow <name>]'
  done
  run "${NQ}" explain "${WS}/.woodpecker" --mermaid --workflow c
  assert_failure 2
  assert_output 'naqsha: no workflow c on the map; it has: a, b'
  workflow b 'steps: ['
  run --separate-stderr "${NQ}" explain "${WS}/.woodpecker" --mermaid
  assert_failure 2
  assert_line '  subgraph g0["starts on: every event"]'
  assert_equal "${stderr}" "naqsha: b.yml isn't YAML yq can read, so it isn't on the map"
}
