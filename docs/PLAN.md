# Plan: Naqsha

> Approved by merging the pull request (PR) that added it. Later big changes go through a PR too.
> This file holds goal, why, phases and scope. It does **not** track tasks; issues do.

## Goal

Each repo whose CI runs on Woodpecker has one map of it: what each workflow's steps need, why, and what their work costs.
A `ready` step checks the needs before the steps run, `naqsha explain` prints the map, and `naqsha lint` holds it to the steps.
From the map, Naqsha says how each workflow saves time, and finds CI work that is wasted.

## Why

A CI step that lacks a key, a service or the clone's history fails late, at the end of a long step, and its log rarely names the fix.
What a workflow needs, and why, lives only in its scripts, so a person or a coding agent that changes CI has to read them all.
And a project that makes its CI faster does it in its own files, so the next project can't copy the speed-up, and nothing compares two steps to see that one wastes work.

## Users

- People whose CI runs on Woodpecker: they need a missing need found in seconds, with its fix, and one place that says what their CI does.
- Coding agents that change that CI: they need the map as JSON (`naqsha explain --json`) and a lint that fails a change that skips the map.

## Constraints

- The program is bash, and runs under macOS's bash 3.2.
- It needs only `bash`, `jq`, `git` and `curl`, plus `yq` and `jsonschema` for `explain` and `lint`.
- `schema/settings.schema.json` is the one statement of the format.
- The repo has no hosted CI: `tests/local-ci` is its CI, and releases are made by hand with `build/publish`.

## Scope

**In scope**
- The `ready` step's settings, and the checks the plugin makes on them.
- The map: `explain`, `lint`, `paths`, `touches`, `ran`, `schema`, `agents`.
- Woodpecker's queue: tasks no agent can take (`queue`, `lint --agents`).
- What a run's work costs, said on the map and by `explain`.
- Practices held against the map and what ran, to find wasted work.

**Out of scope** (named as not being done, so it doesn't slip back in)
- CI systems other than Woodpecker.
- Running or changing the steps themselves: Naqsha checks and maps them, and a step's own runner keeps to its limits.
- More than one setup of a project's CI on one map, such as a public repo and its private copy.
- CI that a program writes when the pipeline starts (Woodpecker's Starlark), until #51 decides it.

## Already built

| What | Where that is shown |
|---|---|
| The `ready` step checks config files, secrets, services, the clone's history and the machine, and fails naming each missing one | README, [A ready step](../README.md#a-ready-step) and [Settings](../README.md#settings); `tests/naqsha.bats` |
| Each need's reason, under `why` | README, [Why each need is there](../README.md#why-each-need-is-there) |
| Workflows with no clone, or that clone with their own program | README, [A workflow with no clone](../README.md#a-workflow-with-no-clone) and [A workflow that clones with its own program](../README.md#a-workflow-that-clones-with-its-own-program) |
| Service containers, and a service named by its secret | README, [Service containers](../README.md#service-containers) and [A service named by its secret](../README.md#a-service-named-by-its-secret) |
| Images, files and caches a workflow makes, and which tool builds an image | README, [Images a workflow makes](../README.md#images-a-workflow-makes) and [Files and caches a workflow makes](../README.md#files-and-caches-a-workflow-makes) |
| Programs the steps run, with their pins and where they come from | README, [Programs the steps run](../README.md#programs-the-steps-run) |
| Rules the steps keep, and what a step runs | README, [Rules the steps keep](../README.md#rules-the-steps-keep) and [What a step runs](../README.md#what-a-step-runs) |
| What a workflow checks, when, at which stage, and where its programs come from | README, [What a workflow checks](../README.md#what-a-workflow-checks) |
| `ready` hands the steps their checks, and `naqsha ran` compares them with what ran (PR #77) | README, [Handing the steps their checks](../README.md#handing-the-steps-their-checks) and [Comparing the checks with what ran](../README.md#comparing-the-checks-with-what-ran) |
| `ready` hands each check the files it gets, so `files: changed` works in any project (PR #89) | README, [Handing the steps their checks](../README.md#handing-the-steps-their-checks) |
| A step's time limits, handed to the steps | README, [Limits](../README.md#limits) |
| What the steps leave, and what cleans it | README, [What the steps leave, and what cleans it](../README.md#what-the-steps-leave-and-what-cleans-it) |
| Where the steps reach, and a repo they read at a pin | README, [Where the steps reach](../README.md#where-the-steps-reach) |
| Running only when the CI process, or a workflow's own files, change (`paths`, `touches`) | README, [Running only when the CI process changes](../README.md#running-only-when-the-ci-process-changes) and [Running only when its own files change](../README.md#running-only-when-its-own-files-change) |
| Handing the steps their settings, and running only when a condition holds | README, [Handing the steps their settings](../README.md#handing-the-steps-their-settings) and [Running only when a condition holds](../README.md#running-only-when-a-condition-holds) |
| Extensions, and the names they know | README, [An extension](../README.md#an-extension) |
| What the map says today about a run's cost, by kind of cost (PR #88) | README, [What a run's work costs](../README.md#what-a-runs-work-costs) |
| Tasks no agent can take: `lint --agents`, and `queue`, which reports and cancels them | README, [Tasks no agent can take](../README.md#tasks-no-agent-can-take) |
| `explain`, `lint`, `paths`, `touches`, `ran`, `queue`, `schema`, `version`, `agents` | README, [Commands](../README.md#commands); `tests/naqsha.bats` |
| Naqsha run in Woodpecker itself | README, [Tests](../README.md#tests); `tests/woodpecker.bats` |
| Releases as one file, and the plugin's image | README, [Releases](../README.md#releases); `build/release`, `build/publish` |

## Phases

Each phase becomes a milestone (GitHub's group of issues with a shared goal) and one or more epics (an epic is a large issue split into smaller ones). Only the current phase is broken into detailed issues.

### Phase 1: The map says what a run's work costs
- **Outcome:** for each kind of cost (getting the repo, getting programs and images, starting things, how much a check covers, when a check runs, reusing results, moving work, skipping work), the map can say what a workflow does, so one project's speed-up can be copied by another.
- **Epics:** #78 (its tasks include #80, #81, #82, #83, #84).
- **Done when:** the README's table of what the map says about a run's cost has no kind of cost the map can't say.

### Phase 2: `explain` says how each workflow saves time
- **Outcome:** each line of `naqsha explain` that is a speed-up says so in a short note, and `naqsha explain --costs` prints each kind of cost with what every workflow does, side by side; `--json` carries the same.
- **Epics:** #86.
- **Done when:** `naqsha explain --costs` runs on this repo's `.woodpecker/` and its tests pass.

### Phase 3: Naqsha finds wasted CI work
- **Outcome:** Naqsha has a list of practices, each with a name, one sentence, its kind of cost and the settings it reads; `naqsha practices` says which each workflow keeps, which it breaks and where, naming both sides of each finding.
- **Epics:** #87.
- **Done when:** `naqsha practices` runs on a repo and names, for a break, both the step that keeps the practice and the one that breaks it.

## Risks and open questions

| Risk / question | Impact | Plan |
|---|---|---|
| Map CI that a program generates (Starlark), or say Naqsha maps YAML only | Projects such as OpenCloud write their CI in Starlark, and have no map | Decided in #51 |
| CI jobs stuck in Woodpecker's queue, which no agent can take, are reported by nothing | A job waits forever, and nobody is told | #70, outside the phases |
| The map's settings for cost may not fit every project | A kind of cost the map can't say for one project | Phase 1 tries each setting on real projects' CI (Lemmy, OpenCloud, Neev) before it is in the schema |

## Success measures

- A missing need fails the `ready` step in seconds, naming the need and its fix.
- An agent that changes CI reads the map first, and `naqsha lint` fails a change that skips it.
- A speed-up one project made can be read off its map and copied to another.
- `naqsha practices` finds wasted work in a project's CI without anyone reading its logs.
