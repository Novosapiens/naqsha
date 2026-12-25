# Naqsha

Naqsha is a Woodpecker CI plugin and command-line tool, written in bash.
A workflow's first step, `ready`, lists what the steps after it need, and Naqsha checks those needs before the steps run.
`naqsha explain` prints the map of a repo's CI, and `naqsha lint` checks it.
It is for anyone whose CI runs on Woodpecker, and for the coding agents that change that CI.
`README.md` is the reference, and `schema/settings.schema.json` is the one statement of the format.

This project uses the Neev plugin: its workflow rules, the active issue and the doc paths load at the start of each session.

## Commands

```bash
bats tests                   # the tests (bats, bats-support and bats-assert on BATS_LIB_PATH)
tests/ci [<commit>]          # this repo's CI on a commit, in the pod this clone's git config names, else here
tests/local-ci               # the same CI, on this machine: naqsha lint, woodpecker-cli lint, then .woodpecker/test.yml run with woodpecker-cli exec
shellcheck bin/naqsha build/release build/publish tests/fake-curl tests/helpers.bash tests/ci tests/local-ci tests/bash-3.2 tests/jq-1.7.1
bin/naqsha explain           # the map of .woodpecker/ (bin/naqsha lint checks it)
bazel build //...            # builds every target; bazel run //:gazelle writes the BUILD files again
build/publish <version> [--image] [--dry-run]   # a release, from a clean checkout of main
```

There is no hosted CI: GitHub Actions doesn't run for this repo, so a PR has no checks on GitHub.
`tests/ci` is the CI. It runs before each `git push` (`tests/ci --install` sets that up) and before a release.
When a pod is set, run the tests there, not on this machine: commit, then `tests/ci`.

## Where things live

- `bin/naqsha`: the whole program. `build/release` turns it into a release's one file, with the schema added at the end.
- `schema/settings.schema.json`: the format of the `ready` step's settings
- `tests/`: bats tests. `tests/fake-curl` stands in for the network, and `tests/woodpecker.bats` runs Naqsha in Woodpecker itself.
- `.woodpecker/test.yml`: this repo's own CI, which starts with a `ready` step
- Goal, phases, scope: `docs/PLAN.md`
- How the system is built (its architecture): `docs/ARCHITECTURE.md`, the explanation of how `bin/naqsha` is built (`README.md` is the reference)
- Decisions: `docs/adr/`, one file per issue, `<issue>-<slug>.md` (`neev-adr new <issue> "<title>"`; each file is an ADR, a decision record, so read the one that covers a thing before changing it)
- Work: GitHub Issues + the Projects board (`gh-board overview`)

## Conventions

- The program must run under macOS's bash 3.2 (`tests/bash-3.2` checks it) and on jq 1.7.1 (`tests/jq-1.7.1` checks it), and needs only `bash`, `jq`, `git` and `curl`, plus `yq` and `jsonschema` for `explain` and `lint`.
- ShellCheck turns on every optional check (`.shellcheckrc`).
- A new setting changes the schema, the README section on it, and the tests, all in the same PR.
- The docs are written in short, plain sentences. Each one says what is true now, not what changed.
- PR titles are Conventional Commits (`feat: <what>`, `docs: <what>`); a squash merge adds the PR number.

## CI: read the map first

This repo's CI is Woodpecker, and Naqsha maps it, so its own rules apply here:
read the map (`bin/naqsha explain --json`), change the `ready` step's settings before the steps that use them, with each need's reason under `why`,
and run `bin/naqsha lint` before committing.
When `ready` fails, fix the need it names; don't work around it in the steps after it.
