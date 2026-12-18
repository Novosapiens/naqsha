#!/usr/bin/env bats
# Naqsha: a workflow's ready step is a Woodpecker plugin whose settings say what the steps after it
# need. As the plugin it checks each need in the checkout and fails, naming each missing one, so
# Woodpecker starts no step after it; a hint is only noted; kinds it doesn't know go to the
# extension its settings name. explain prints the map, lint holds .woodpecker/ to the schema.
# Each plugin test plays Woodpecker: the settings, handed to the program as Woodpecker hands them
# (PLUGIN_<NAME>: a list joined with commas, a map as JSON), in a checkout of its own (CI_WORKSPACE).
# Stand-ins: curl (fake-curl) for the services; an extension script that knows one kind, widgets.
load helpers

setup() {
  naqsha_setup
  NQ="${NAQSHA_ROOT}/bin/naqsha"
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
  assert_line '  lists no needs: it has no clone, so nothing to check'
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
      configs: {bazel: .bazelrc}
      uses: {runners: 2, cache: 1-5}
      settings: {file: config.json, keys: [ci.engine]}
      extension: ./ext
      widgets: [here]
  - name: test
    image: bash
    commands: [make test]'
  workflow gate 'skip_clone: true
steps:
  - name: passed
    image: bash
    commands: [echo ok]'
  run "${NQ}" lint "${WS}/.woodpecker"
  assert_success
  assert_output 'naqsha lint: 1 ready steps, all as the schema says'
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

@test "the program runs from a copy of its own folder alone, with nothing of the repo around it" {
  local alone="${BATS_TEST_TMPDIR}/alone" tools="${BATS_TEST_TMPDIR}/tools" t at
  mkdir -p "${alone}" "${tools}"
  mkdir -p "${alone}/naqsha"
  cp -RL "${NAQSHA_ROOT}/bin" "${NAQSHA_ROOT}/schema" "${alone}/naqsha/"
  # Only the tools it names (bash, jq, yq, jsonschema, git, curl) and the system's basic ones.
  for t in bash jq yq jsonschema git curl dirname mktemp cat sed rm uname; do
    at=$(command -v "${t}") || fail "no ${t} for the test"
    ln -s "${at}" "${tools}/${t}"
  done
  workflow test 'steps:
  - name: ready
    image: naqsha
    settings: {configs: {bazel: .bazelrc}}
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
  assert_line '    config bazel: [.bazelrc](.bazelrc)'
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
