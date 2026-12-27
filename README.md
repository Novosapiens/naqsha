<p align="center"><img src="docs/logo.svg" width="96" alt="Naqsha logo"></p>

# Naqsha: CI Map

Naqsha (نقشہ, नक़्शा: "map") is a [Woodpecker CI](https://woodpecker-ci.org) plugin.
It checks what each workflow's steps need before they run, and prints the map of your CI.

This README is the reference: what a ready step's settings may say, what the plugin checks, and the commands that print and check the map.

Each workflow in `.woodpecker/` says what its steps need before they run: config files, secrets, services, the clone's history, the machine.
It also says what its steps do, and why each need is there.
Its first step, `ready`, is a Woodpecker plugin step: `image` is this plugin, and its `settings` are the needs.
When one is missing, the step fails and names each one, and Woodpecker starts no step after it.
So a missing key or an unset service is found in seconds, with its fix, not at the end of a long step.
And when a system goes, the map still says what the steps did with it.

`naqsha explain --mermaid` draws the map as [a picture](#the-map-as-a-picture).

The one statement of the format is [`schema/settings.schema.json`](schema/settings.schema.json).
The formats it was modelled on are in [Where the CI map comes from](docs/ARCHITECTURE.md#where-the-ci-map-comes-from).

Naqsha maps one setup of a project's CI.
Some CI runs differently in different setups: a public repo and a private copy of it, each with its own secrets and registry, as [opencloud-eu/opencloud](https://github.com/opencloud-eu/opencloud)'s `PROFILES` does.
The map is of one of them; what the other needs isn't on it.
Naqsha reads YAML: CI that a program writes when the pipeline starts is mapped from the pipelines it writes (see [CI a program writes](#ci-a-program-writes)).

## A ready step

```yaml
steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the project and runs its tests on the files a change touched.
      configs: {bazel: [.bazelrc, .github/ci.bazelrc], shellcheck: .shellcheckrc}
      options: {shellcheck: -f json1}
      files: [.mergify.yml]
      history: full
      machine: [linux, awake]
      services: [https://status.example.com/health]
      images: [ghcr.io/example/tools:1.2.3]
      uses: {runners: 2, cache: 1-5}
      secrets: &secrets
        GH_TOKEN: {from_secret: gh_token}
      placeholder: not-set-yet
      hints: {services: [https://traces.example.com]}
      extension: tools/ci-needs
      why:
        configs:
          bazel: Bazel builds the project and runs its tests.
          shellcheck: ShellCheck checks the scripts the tests run.
        options: {shellcheck: the step reads ShellCheck's findings as JSON.}
        files: {.mergify.yml: the tests check the merge queue's rules.}
        history: the tests compare the change with the main branch.
        machine: {linux: the tests' tools are built for Linux., awake: a long run must not stop when the machine sleeps.}
        services: {"https://status.example.com/health": the tests call the status service.}
        images: {"ghcr.io/example/tools:1.2.3": the steps start from the tools' image.}
        uses: {runners: the tests run in two runners at once., cache: the downloads are kept in the cache.}
        secrets: {GH_TOKEN: the tests read the repo through GitHub.}
        hints: {services: {"https://traces.example.com": each step sends its trace there.}}
  - name: test
    image: bash
    environment: *secrets
    commands: [make test]
```

A plugin step has no `commands` or `environment`.
Each secret the steps after `ready` get goes under `secrets`, under the variable name they get it as; a YAML anchor shares it with them.

### Steps with `depends_on`

Woodpecker runs a workflow's steps in order, so none starts after a failed `ready`.
Once any step has a `depends_on` (an empty one too), that order is gone: each step waits only for the steps it names, and one that names none starts at once, even when `ready` fails.
So in such a workflow each step after `ready` waits for it, itself or through a step it names:

```yaml
  - name: install
    depends_on: [ready]
  - name: test
    depends_on: [install]
```

`naqsha lint` fails on a step that doesn't.
A workflow's own `depends_on`, at the top of its file, names other workflows: each has its own `ready` step, so `lint` doesn't check it.

## Why each need is there

`does` is one plain sentence: what the workflow's steps do.
`why` holds a plain sentence for each need, in the needs' own shape:

| A need given as | Its reason is at | Example |
| --- | --- | --- |
| A map's key (`configs`, `options`, `programs`, `uses`, `secrets`, `reaches`) | `why.<kind>.<key>` | `why.configs.bazel` |
| A list's item (`files`, `machine`, `services`, `images`, `takes`, `leaves`, `keeps`, `cleans`, `alone`, `once`) | `why.<kind>.<item>` | `why.files.".mergify.yml"` |
| One value (`history`, `settings`, `only`) | `why.<kind>` | `why.history` |
| A service named by its secret (`{secret: NAME}`) | `why.services."secret:NAME"` | `why.services."secret:ROCKETCHAT_WEBHOOK"` |
| A hint | the same, under `why.hints` | `why.hints.services."https://traces.example.com"` |

An extension's kinds follow the same shape: a map's key, a list's item, or one value.
A kind with a list of paths (`configs: {bazel: [.bazelrc, .github/ci.bazelrc]}`) has one reason for the tool.

The plugin doesn't check `does` or `why`: they are for the map.
`naqsha lint` fails on a ready step without `does`, on a need with no reason, and on a reason that names no need.
So a need taken off takes its reason with it, and the map never says a step needs what it doesn't.

## A workflow with no clone

A workflow that only waits for others and reports (a gate), or sends a run's trace, has no clone (`skip_clone: true`).
It still needs things: a secret, a service it calls, a program on the agent, the machine.
So it starts with a `ready` step too, which checks what needs no checkout: `secrets`, `services`, `images`, `machine`, and the extension's kinds.

```yaml
skip_clone: true
depends_on: [lint, test]
steps:
  - name: ready
    image: naqsha
    settings:
      does: Passes once every workflow it waits for passed.
      services: [https://ci.example.com/api]
      extension: ci-needs
      why:
        services: {"https://ci.example.com/api": it reads their statuses from the CI server.}
  - name: passed
    image: bash
    commands: [ci-passed lint test]
```

Its workspace is empty, so `naqsha lint` fails on a need there that reads the checkout (`configs`, `files`, `history`, `settings`, at the top or under `hints`), on a place under `reaches` that reads a file in the checkout (`<file>#<NAME>`, or a `pin`), and on an extension that is a file in the checkout (`tools/ci-needs`): name a program on the agent's `PATH` instead.
Every workflow with steps has a `ready` step first, with a clone or without one, so none is missing from the map.

## A workflow that clones with its own program

A workflow can clone with its own program, a plugin step before `ready`, in place of Woodpecker's clone.
It sets `skip_clone: true`, its first step is that clone step, and the `ready` step's `clone` setting names it: `clone: step:<name>`.

```yaml
skip_clone: true
steps:
  - name: clone
    image: neev-clone
    settings: {depth: 0}
  - name: ready
    image: naqsha
    settings:
      does: Runs the tests.
      clone: step:clone
      files: [Makefile]
      why:
        files: {Makefile: the tests run through it.}
  - name: test
    image: bash
    commands: [make test]
```

The clone step goes there and not in a `clone:` section because Woodpecker's local backend runs its own clone for any step in that section, whatever image it names.
The workflow has a checkout, so its needs may read it, as in a workflow with Woodpecker's clone.
Each reader of the `ready` step (`lint`, `explain`, `paths`) skips that one clone step first.
The map says each workflow's clone: the clone step and its image, `Woodpecker's`, or `none` (see [How a workflow gets the repo](#how-a-workflow-gets-the-repo)).
In `explain --json`, `clone_step` is `{name, image}` for a clone step, else `null`.

`naqsha lint` fails on a `clone` that names no step, or a step that isn't the first one, right before `ready`.
It fails on a clone step with commands or an entrypoint, or with no image: a clone step is a plugin step, whose image is the program that clones.
It fails on a clone step in a workflow without `skip_clone: true`, which Woodpecker would clone too.
In a workflow where a step has `depends_on`, it fails when `ready` doesn't list the clone step in its `depends_on`, as `ready` would run before the checkout is there.

## How a workflow gets the repo

Getting the repo is often the first cost of a workflow, paid once each run.
The `ready` step's `clone` setting says how the workflow gets it, as a map:

| Key | What it says |
| --- | --- |
| `by` | `step:<name>`: the [clone step](#a-workflow-that-clones-with-its-own-program) `<name>` clones; left out, Woodpecker's own clone does |
| `history` | `full`, the whole history; `shallow`, the last commits (a depth); `partial`, one commit, its files fetched as they are needed |
| `lfs` | Whether it runs Git LFS, which fetches the large files the repo keeps apart |
| `submodules` | Whether it clones the repo's submodules too |
| `from` | The lasting copy it starts from, so it fetches only what is new: a cache a workflow [makes](#files-and-caches-a-workflow-makes) (`makes.caches`), or a source the extension [declares](#the-names-it-knows); left out, it starts from nothing |
| `merged` | `true`: it checks out the change merged into its base branch; `false`: the branch alone |

`clone: step:<name>` is the short form of `clone: {by: step:<name>}`.

Woodpecker's own clone is the plugin [`woodpeckerci/plugin-git`](https://github.com/woodpecker-ci/plugin-git), and a workflow's `clone:` block sets it.
Naqsha reads that block: `history` from its `partial` and `depth`, `lfs` from `lfs`, `submodules` from `recursive`, and `merged` from `merge-pull-request`.
For what the block doesn't set, it takes the plugin's defaults: one commit (`partial`), Git LFS, the submodules, and the branch alone.
So a workflow with no `clone:` block, as in Woodpecker's own repo, clones that way.
The map needs only `from` for Woodpecker's clone, as the file says the rest.
A clone step is a program Naqsha can't read, so for one the map says each key.

A public project's clone, with the whole history and no LFS, from a copy kept on the agent:

```yaml
clone:
  - name: git
    image: woodpeckerci/plugin-git:2.6
    settings: {partial: false, lfs: false}
steps:
  - name: ready
    image: naqsha
    settings:
      does: Compares the change with main.
      leaves: []
      history: full
      clone: {from: repo-mirror}
      why:
        history: the steps compare the change with main.
  - name: diff
    image: bash
    commands: [git diff main...HEAD]
```

`naqsha explain` prints one line for each workflow: who clones, how much history, LFS or not, submodules or not, what it starts from, merged or not.

```text
  clone: Woodpecker's, the whole history, no Git LFS, submodules, starts from repo-mirror, the branch alone
```

A workflow with no clone says `clone: none`.
In `explain --json`, `clone` is `{by, image, history, lfs, submodules, from, merged}`, with `by` `woodpecker` or `step:<name>`, and `null` for a key a clone step's map doesn't say; it is `null` for a workflow with no clone.

`naqsha lint` fails on:

- a `history`, `lfs`, `submodules` or `merged` that the map says for Woodpecker's clone and that isn't what its `clone:` block does;
- a `from` that no workflow makes and the extension doesn't declare;
- a `clone` map in a workflow with `skip_clone: true` and no `by: step:<name>`;
- the need `history: full` in a workflow whose clone is shallow or partial.

The plugin checks nothing of `clone`.

## CI a program writes

Some projects don't write their CI as YAML.
A program writes the pipelines when each one starts, such as the 4,124 lines of Starlark in [opencloud-eu/opencloud](https://github.com/opencloud-eu/opencloud)'s `.woodpecker.star`.
Woodpecker can't run that program itself: a configuration service, which Woodpecker calls for each pipeline, runs it and hands Woodpecker the YAML it writes.
Naqsha maps the pipelines the program writes, not the program:

- **Its checks:** the program puts a `ready` step first in each pipeline it writes, with the settings in this README.
  The plugin checks those needs when the pipeline runs, as it does in a YAML workflow.
- **Its map:** the project saves what the program writes into a folder, a file for each event or case it cares about, and runs `naqsha lint <folder>` and `naqsha explain <folder>` on it.

```yaml
# ci/generated/pull_request.yml: what the program writes for a pull request
steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the project and runs its unit tests.
      files: [Makefile]
      leaves: []
      why:
        files: {Makefile: the tests run through it.}
  - name: test
    image: bash
    commands: [make test]
```

Naqsha doesn't run the program.
What it writes depends on what Woodpecker hands it: the event, the pull request's title, the cron's name, whether the repo is public.
So the map is of the cases in the folder, and of no others.

## Settings

| Setting | What it says | What the plugin checks |
| --- | --- | --- |
| `configs` | Each tool's own config file, which holds its project-wide options: a path, or a list of them | The file is in the checkout |
| `options` | The options a step passes a tool for its run alone | Nothing: said on the map |
| `files` | Other files the steps read | Each is in the checkout |
| `history` | `full`: the steps read the repo's whole history | The clone isn't shallow |
| `machine` | `darwin` or `linux`, and `awake` | The machine's system; `awake`: `caffeinate` or `systemd-inhibit` is there |
| `services` | A URL the steps call, a [service container](#service-containers) the workflow starts, a name the extension knows, or `{secret: NAME}`, a [service named by the secret](#a-service-named-by-its-secret) that holds its address | A URL answers (any HTTP status but 5xx), and so does the address in a secret, never printed; a container is only noted; `lint` fails on a container that `services` doesn't list, on a name the extension doesn't [declare](#the-names-it-knows), and on a secret that `secrets` doesn't list |
| `images` | An image the steps start: a reference with a registry, tag or digest, or a name the extension knows | A reference can be pulled, asked with `crane`, `skopeo` or `docker`; with none, a note; `lint` fails on a name no workflow makes that the extension doesn't [declare](#the-names-it-knows) |
| `programs` | Each program the steps run, by its name: where it comes `from`, the file that pins its version (`pin`), one `fallback` site, the `steps` that run it, and whether it is `compiled` | A program from an `https://` URL answers, else its fallback, and the log says which; `lint` checks the rest (see below) |
| `takes` | What the steps use that other steps make: each a file or cache a workflow `makes`, or a source the extension knows | One the extension [declares](#the-names-it-knows) is asked of it; one a workflow makes is only noted; `lint` fails on one that no workflow makes (see [below](#files-and-caches-a-workflow-makes)) |
| `uses` | How much of each place with a limit the steps take: a number, or `<least>-<most>` | Nothing: said on the map, for a tool that counts the places |
| `limits` | What the steps must stay within, beside what they take (`uses`): `time`, a duration (`30m`, `1h30m`, `90s`) for each step, or by step name (`{lint: 30m}`) | Nothing; handed to the steps in the settings file, in seconds (see below); `lint` fails on a step name no step after ready has |
| `leaves` | What the steps leave behind that something must clear (caches, files on the agent, published images); `[]` when nothing | Nothing; `lint` fails without it, and on a thing left that no workflow cleans (see below) |
| `keeps` | What the steps leave on purpose, for good (a release, a published version, a pushed tag) | Nothing; `lint` asks no cleaner for it, and fails on a workflow that cleans it (see below) |
| `cleans` | What the steps clear that workflows leave | Nothing; `lint` fails on one that no workflow leaves |
| `alone` | What only one step may use at a time | Nothing: said on the map |
| `once` | The programs the steps of one run start only once | Nothing: said on the map; `lint` fails on one that is no program on the list (see [below](#programs-started-once-a-run)) |
| `secrets` | The secrets the steps get, under their variable names | Each is set, and isn't the `placeholder` |
| `reaches` | Every place a token lets the steps read or write: `self`, a git repo, an image repository, a package, or `<file>#<NAME>`; each with its `access` (`read` or `write`), its `token` (none for a public repo the steps only read), and the `pin` that fixes the commit they read, if one does | A repo on GitHub is reached by its token with its access, or read with no token; any other place is the extension's, else noted; `lint` fails on a token `secrets` doesn't list, and a `pin` not in the checkout (see below) |
| `placeholder` | A value a secret holds while it isn't really set | |
| `settings` | Settings the steps read from the project's config file: `{file, schema, keys, to}` | Each key has a value, the file's or the schema's default; then they are written to `to` for the steps |
| `hints` | Needs the steps do without, of the kinds above | A missing one is only noted |
| `extension` | A command that checks the kinds the schema doesn't know | See below |
| `does` | What the workflow's steps do: one plain sentence | Nothing: said on the map; `lint` fails without it |
| `why` | Why each need is there, in the needs' shape | Nothing: said on the map; `lint` fails on a need without one |
| `makes` | What the workflow's steps make for others' steps: `images`, each by its bare name, with what builds it (a tool, or a plugin step of the workflow), what it holds and lacks, its check, and the files that give it its name (`key`); [`files` and `caches`](#files-and-caches-a-workflow-makes), each by a name that `takes` gives, a cache with what keys it (`key`) and where it lives (`at`) | The first `builder` that works here, handed to the steps; `lint` holds each image a step starts by a bare name to the workflow that makes it, a plugin step builder to its step, each name taken to the workflow that makes it, and each cache made to a cleaner (see below) |
| `rules` | Rules the steps keep that the needs don't say: each a sentence (`rule`) with what holds the steps to it (`by`: a file, `<file>: <name>`, or `none`) | Nothing; `lint` checks each `by` is there (see below) |
| `runs` | The hand-written programs each step goes through, by step name, in order: `<file>` or `<file>: <name>` | Nothing; `lint` checks the chain holds (see below), and `paths` counts each file |
| `moves` | What each step sends to another machine, by step name: each `{what, to, sends}` | Nothing; `lint` checks each name is on the map (see [below](#what-a-step-sends-to-another-machine)) |
| `checks` | The checks the steps run, by name, each with its tool, its step, the files it gets, its own `stage` and what it `reuses` | Nothing; [handed to the steps](#handing-the-steps-their-checks) in the settings file; `lint` fails on a step or a stage that isn't there and on a `reuses` that names no cache, and warns on a repeat, on a program whose source the map doesn't say, and on a `when` its step doesn't say (see below); [`naqsha ran`](#comparing-the-checks-with-what-ran) compares them with what the steps ran |
| `stage` | Where the workflow stands on a change's way, one word or a list: `pull-request`, `merge-queue`, `after-merge`, `nightly`, or the project's own word | Nothing; handed to the steps in the settings file, as a list; the columns of `explain --checks`; `lint` warns when the stages and the `when`'s events don't match (see below) |
| `only` | A condition the steps do their work on: a name the extension [declares](#the-names-it-knows) under `only`, or a map of them by step name, a condition for each step | Asked of the extension first; when it doesn't hold, `skip` is written for the steps, nothing else is checked, and ready passes (see [below](#running-only-when-a-condition-holds)); as a map, each step's answer is written under `skips`, and every need is checked ([a condition for one step](#a-condition-for-one-step)); `lint` fails on a name the extension doesn't declare, on `only` with no extension, and on a step name no step after ready has |
| `clone` | `step:<name>`: the workflow [clones with its own program](#a-workflow-that-clones-with-its-own-program), the plugin step `<name>` before `ready` | Nothing; `lint` fails when that step isn't first, is no plugin step, or the workflow doesn't set `skip_clone: true` |
| `exceptions` | The [practices](#practices-the-same-work-for-less) the workflow breaks on purpose, each by its name, with the reason | Nothing; `naqsha practices` names each break it excuses with the reason, and `lint` doesn't warn of it; `lint` fails on one with no reason, and on a name that is no practice |
| `trigger` | Where its `when`'s file list comes from: `ci-changes`, the CI process's paths; `own-changes`, the paths its own needs name; `by-hand`, written by hand, as a choice | Nothing; `lint` fails when a derived list isn't what it should be, and warns on a hand-written one with no `trigger` (see below) |

Woodpecker hands each setting to the plugin as a variable, `PLUGIN_<NAME>`: a list of plain values joined with commas, a map as JSON.
So an item with a comma in a top-level list (`files: ["a,b.txt"]`) would reach the plugin as two, and `lint` fails on one; inside a map (`configs`, `hints`) a comma is kept.
The plugin reads them back by the schema, and refuses a setting it doesn't know.

## What a run's work costs

This table is a reference: for each kind of cost a run's work has, the settings that say it, and one speed-up a project can say with them.
A project looks up a speed-up it made, to say it on the map, or one it could copy.
The second column names each setting by its path in the schema, with `<name>` for a key the project chooses.

| Kind of cost | Said with | A speed-up said with them | Not said yet |
| --- | --- | --- | --- |
| Getting the repo | [`clone`](#how-a-workflow-gets-the-repo), [`history`](#settings) | The clone starts from a lasting copy (`clone: {from: repo-mirror}`) and stays shallow, and only the workflow that compares with `main` says `history: full` | |
| Getting programs and images | [`programs.<name>.from`](#programs-the-steps-run), [`programs.<name>.pin`](#programs-the-steps-run), [`programs.<name>.steps`](#programs-the-steps-run), [`programs.<name>.compiled`](#programs-the-steps-run), [`images`](#settings), [`makes.images.<name>.holds`](#images-a-workflow-makes), [`makes.images.<name>.key`](#images-a-workflow-makes) | A tool comes from the step's image, not a download: `programs: {shellcheck: {from: "image:steps"}}`; the image is built again only when a file its `key` names changes | |
| Starting things | [`services`](#service-containers), [`once`](#programs-started-once-a-run) | A database starts once, as a container beside the steps, not in each step: `services: [database]` | How long a program takes to start |
| How much a check covers | [`checks.<name>.files`](#what-a-workflow-checks), [`checks.<name>.when`](#when-a-check-runs) | A pull request's lint gets the changed files, and every file only when the lint's own files change: `files: changed`, `when: {every-files-when: [ci/lint/**]}`; the ready step gives the check its `list` of files | The files `reached` stands for, which only the project's build tool knows |
| When a check runs | [`stage`](#stages-and-events), [`checks.<name>.stage`](#a-checks-own-stage), [`checks.<name>.again`](#what-a-workflow-checks) | A check runs in full once, in the merge queue, not on each pull request too: `stage: merge-queue`, `files: every` | |
| Reusing results | [`makes.caches.<name>.key`](#files-and-caches-a-workflow-makes), [`makes.caches.<name>.at`](#files-and-caches-a-workflow-makes), [`makes.caches.<name>.cleaned-by`](#files-and-caches-a-workflow-makes), [`takes`](#files-and-caches-a-workflow-makes), [`checks.<name>.reuses`](#a-checks-own-stage) | One workflow fills a cache keyed by the lock file and the program's version, kept on the agent's disk, and the others restore from it: `makes: {caches: {deps: {key: [composer.lock, "program:php"], at: agent}}}`, `takes: [deps]` | |
| Moving work to another machine | [`uses`](#settings), [`alone`](#settings), [`moves.<name>`](#what-a-step-sends-to-another-machine) | The engine gets only the parts of the checkout and the image it lacks: `moves: {test: [{what: repo, to: engine, sends: missing}]}` | How long a move takes |
| Skipping work nothing needs | [`trigger`](#running-only-when-its-own-files-change), [`only`](#running-only-when-a-condition-holds) | A workflow runs only when its own files change, `trigger: own-changes`, or does its work only when there is some, `only: main-changed`; one step passes without its work when it has none, `only: {conflicts: has-conflicts}` | Stopping Woodpecker from starting a step that has nothing to do |

### The same work, said two ways

Two workflows that do the same work in different ways say it in the same words, so the map shows what differs.

The first workflow gets ShellCheck from the step's image, and checks the files a change touched:

```yaml
# .woodpecker/lint.yml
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
```

The second downloads ShellCheck while the step runs.
Only `programs` differs, so the map shows the download:

```yaml
# .woodpecker/lint.yml
steps:
  - name: ready
    image: naqsha
    settings:
      does: Finds mistakes in the shell scripts a change touched.
      stage: pull-request
      programs:
        shellcheck:
          from: "https://github.com/koalaman/shellcheck/releases/download/v0.10.0/shellcheck-v0.10.0.linux.x86_64.tar.xz"
          pin: .woodpecker/lint.yml
      checks:
        shellcheck: {does: Finds mistakes in shell scripts., step: lint, tool: shellcheck, files: changed}
      leaves: []
      why:
        programs: {shellcheck: The lint step runs ShellCheck.}
  - name: lint
    image: alpine:3.20
    commands:
      - wget -qO- https://github.com/koalaman/shellcheck/releases/download/v0.10.0/shellcheck-v0.10.0.linux.x86_64.tar.xz | tar -xJ
      - ./shellcheck-v0.10.0/shellcheck ci/*.sh
```

Its `pin` is the workflow's own file, as the URL in it says the version.

A third checks every file, not the changed ones.
Against the first workflow, only the check's `files` differs:

```yaml
# .woodpecker/lint.yml
steps:
  - name: ready
    image: naqsha
    settings:
      does: Finds mistakes in every shell script.
      stage: pull-request
      images: [koalaman/shellcheck-alpine:v0.10.0]
      programs:
        shellcheck: {from: "image:koalaman/shellcheck-alpine:v0.10.0"}
      checks:
        shellcheck: {does: Finds mistakes in shell scripts., step: lint, tool: shellcheck, files: every}
      leaves: []
      why:
        images: {"koalaman/shellcheck-alpine:v0.10.0": The lint step starts from ShellCheck's image.}
        programs: {shellcheck: The lint step runs ShellCheck.}
  - name: lint
    image: koalaman/shellcheck-alpine:v0.10.0
    commands: [shellcheck ci/*.sh]
```

So `naqsha explain --checks` says, for each, where ShellCheck comes from and which files it gets.

### What explain says of each cost

Each setting in the table has a note for each of its values: its kind of cost, and one sentence on what the value does to it.
`naqsha explain` prints the note under the line of the setting, indented, as `<kind of cost>: <note>`.
The first workflow above has this under its program line:

```text
    program shellcheck: from the image koalaman/shellcheck-alpine:v0.10.0, no pin — The lint step runs ShellCheck.
      Getting programs and images: from the step's image, so no download while the step runs
      Getting programs and images: no pin, so its version can change from one run to the next
```

The clone has a note in every workflow, so a workflow with no ready step has one too.
With `--json`, each workflow has `costs`, a list of its notes, and each need has `costs`, the notes of its line, when it has some.
A note is `{path, subject, kind, setting, value, note}`: `path` is where the setting is in the ready step's settings (`["clone"]` for the clone), `subject` is what it is about (`program shellcheck`), and `setting` is its name in the table.
An extension's own kinds have no notes: its `explain` says its own lines.

`naqsha explain --costs` prints the map by kind of cost: a part per kind, in the table's order.
A part has a row per workflow, or per check where the kind has a check's setting (`checks.<name>.files`), with each of the row's notes.
A row the map has no setting for says `says nothing`.
For the first workflow above, its first four parts are:

```text
Getting the repo:
  lint: clone: starts from nothing, so it fetches the repo each run; clone: gets one commit, and fetches each file only when it is read

Getting programs and images:
  lint: image koalaman/shellcheck-alpine:v0.10.0: pulled before its step starts, unless the machine has it already; program shellcheck: from the step's image, so no download while the step runs; program shellcheck: no pin, so its version can change from one run to the next

Starting things:
  lint: says nothing

How much a check covers:
  lint check shellcheck: gets only the files a change touched
```

With `--json`, `explain --costs` prints one object: `kinds`, a list of `{kind, notes, rows}` in the same order, and `unreadable`.
`notes` is the table's every `{setting, value, note}` for that kind, and each row is `{workflow, costs}`, or `{workflow, check, costs}`, with `costs` the row's notes (`[]` when the map says nothing).

## Practices: the same work for less

A practice is a way to do a run's work for less, held against the map: two like things on it that do the same work two ways, where one way costs more.
`naqsha practices` says, for each practice, which workflows keep it, which break it, and where the map says too little to judge.
A break names both sides: the step that breaks the practice, and the step on the maps that does the same work for less, when one does.
It says the setting to change, too.

| Practice | Kind of cost | It is broken by | Reads |
| --- | --- | --- | --- |
| `programs-from-an-image` | Getting programs and images | A program downloaded from an `https://` URL while the steps run, which an image on the maps holds: one a program comes `from` (`image:<name>`), or one whose `makes.images.<name>.holds` lists it | `programs.<name>.from`, `makes.images.<name>.holds` |
| `changed-files-on-a-pull-request` | How much a check covers | A check that gets `every` file on a pull request, where a check of the same tool gets the `changed` (or `reached`) files there | `checks.<name>.files`, `checks.<name>.tool`, `checks.<name>.stage`, `stage` |
| `passed-files-not-checked-again` | When a check runs | A check after the merge (`after-merge`, not `pull-request`) that runs a tool again on files that overlap those a pull request's check of the same tool passed, in the same repo, with no [`again`](#what-a-workflow-checks) | `checks.<name>.again`, `checks.<name>.files`, `checks.<name>.stage`, `stage` |
| `git-lfs-only-with-lfs-files` | Getting the repo | A [clone](#how-a-workflow-gets-the-repo) that runs Git LFS as its `clone:` block or its clone step's `clone.lfs` says, in a repo whose `.gitattributes` files send no path to LFS | `clone.lfs`, the `clone:` block's `lfs`, `.gitattributes` |
| `started-once` | Starting things | A program each of several `steps` starts, which another workflow starts [`once`](#programs-started-once-a-run) a run | `programs.<name>.steps`, `once` |
| `slow-checks-off-pull-requests` | When a check runs | A check on each pull request that is slow (the median of its times is 300 seconds or more) and seldom fails (in at most one run of 20) | `checks.<name>.stage`, `stage`, the `ran` lines' `seconds` and `result` |
| `caches-that-hit` | Reusing results | A check that `reuses` a cache and found no result in it on most runs | `checks.<name>.reuses`, `makes.caches.<name>.key`, the `ran` lines' `cache` |

Two practices are judged where the map can't say enough:

- `git-lfs-only-with-lfs-files` can't judge a clone that runs Git LFS only by the git plugin's default, as its `clone:` block doesn't set `lfs`: the workflow never chose it.
- The last two need what ran: each `ran` line can say a check's [`seconds`, `cache` and `result`](#comparing-the-checks-with-what-ran). With no report, or fewer than 5 runs that say what a practice reads, a check can't be judged.

`NAQSHA_SLOW_SECONDS` (default 300) sets what counts as slow, and `NAQSHA_LEAST_RUNS` (default 5) how many runs a check needs.

A workflow that breaks a practice on purpose says so in its `ready` step's settings, with the reason, as `again` does for a check:

```yaml
exceptions:
  changed-files-on-a-pull-request: The schema check must see every file, as one file can break another.
```

Its break is then excused: `naqsha practices` names it with the reason, and `lint` doesn't warn of it.
An exception needs no reason under `why`, as it is its own reason.
`naqsha explain` prints each one as `breaks the practice <name> on purpose — <reason>`.

### Practices across many repos

`naqsha practices` takes several maps at once, so a finding can name a step in another repo that does the same work for less.
Each map is a folder of workflows, or a file that `naqsha explain --json` wrote, such as the maps Neev keeps of the repos it sets up:

```bash
naqsha explain --json repo-a/.woodpecker >maps/repo-a.json
naqsha practices maps/repo-a.json maps/repo-b.json --ran runs/b-1.tsv --ran runs/b-2.tsv
```

A `--ran` report belongs to the map named before it (here, `repo-b`'s), or the first map when none is before it.
Each `ran` line counts for the one workflow of that map whose `ready` step has its check; a line whose check is in no workflow there, or in several, isn't counted.
A map's repo is its `repo`, the `origin` remote's GitHub name that `explain --json` says, else the folder or file it came from.
With several maps, each side of a finding is named with its repo:

```text
practice programs-from-an-image (Getting programs and images; from naqsha): A program that an image on the maps holds comes from that image, not from a download while the steps run.
  keeps: owner/repo-a lint
  breaks: owner/repo-b lint, step lint: program shellcheck is downloaded from https://github.com/koalaman/shellcheck/releases/download/v0.10.0/shellcheck-v0.10.0.linux.x86_64.tar.xz while the steps run; where owner/repo-a lint: gets shellcheck from the image koalaman/shellcheck-alpine:v0.10.0. To change: programs.shellcheck.from: image:koalaman/shellcheck-alpine:v0.10.0, with the step started from that image
naqsha practices: 7 practices; 1 to change, 0 excused, 0 can't be judged
```

A practice with nothing on the maps to judge says so.
`naqsha practices` exits 1 when a break isn't excused, and 2 for a map or report it can't read.

With `--json`, it prints one object: `repos`, each map's repo, and `practices`, each `{name, says, cost, reads, from, keeps, breaks, excused, unjudged}`.
`keeps` is each `{repo, workflow}` that keeps it; each of `breaks` and `excused` is `{repo, workflow, step, file, what, like, change}`, `like` the other side (`{repo, workflow, step, what}`, or `null`), and an excused one has its `reason`; each of `unjudged` is `{repo, workflow, step, what, why}`.

`explain --json` says what the practices read that the settings don't: `repo`, the repo's name on GitHub (`null` when it has none); `lfs_files`, whether its `.gitattributes` files send a path to Git LFS (`null` when it can't tell); and for each workflow, `clone_defaults`, the keys of its clone that are the git plugin's defaults, as its `clone:` block doesn't set them.

### Practices in lint

`naqsha lint` holds each practice against the folder's own map, with no report.
It warns on each break the map doesn't excuse, naming the workflow, the other side and the setting to change, so `lint --strict` fails on it:

```text
full.yml: warning: it breaks the practice changed-files-on-a-pull-request: check sh gets every file on a pull request; where lint, step lint: check sh of the same tool, shellcheck, gets the changed files: change checks.sh.files: changed, with when.every-files-when for the files that change what it finds, or say under exceptions why it breaks it
```

It fails on an exception with no reason, and on one that names no practice it knows.

### A practice of an extension's

An extension can add practices that only its project's tools know, such as a build tool's flags.
It prints them for the word `practices`, as a JSON list in the same form as Naqsha's own, which [docs/adr/108-practices-and-their-exceptions.md](docs/adr/108-practices-and-their-exceptions.md) decides:

```json
[{"name": "bazel-config", "says": "A workflow that runs Bazel names its .bazelrc, where its cache flags are.", "cost": "Reusing results",
  "reads": ["programs.bazel", "configs.bazel"],
  "rule": ".maps[] | .repo as $r | .workflows[] | select(.ready.settings.programs.bazel != null) | {repo: $r, workflow, step: null, what: \"its steps run Bazel\", verdict: (if .ready.settings.configs.bazel then \"keeps\" else \"breaks\" end), like: null, change: \"configs.bazel: .bazelrc\"}"}]
```

`rule` is a jq program.
Its input is `{maps, runs, limits}`: `maps`, each repo's map as `explain --json` prints it, with `repo`; `runs`, each `ran` line placed on its workflow, `{repo, workflow, check, seconds, cache, result}`; and `limits`, `{slow_seconds, least_runs}`.
It prints a result for each thing it judges: `{verdict, repo, workflow, step, what}`, with `verdict` `keeps`, `breaks` or `unjudged`; a break has `like` and `change`, and an unjudged one `why`.
`naqsha practices` and `lint` hold an extension's practices against the map with the rest, and a practice of the same name as one of Naqsha's is left out.
An extension that doesn't know the word adds none.

## Service containers

A workflow's own `services:` block starts containers beside its steps: a database, a cache, a mail server.
`services` names each one, so the map has it, with its reason:

```yaml
# .woodpecker/test.yml, after Lemmy's .woodpecker.yml
services:
  database:
    image: pgautoupgrade/pgautoupgrade:18-alpine
    environment: {POSTGRES_USER: lemmy, POSTGRES_PASSWORD: password}

steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds Lemmy and runs its tests against Postgres.
      services: [database]
      leaves: []
      why:
        services: {database: The tests read and write Postgres.}
  - name: test
    image: rust:1.89
    commands: [cargo test]
```

Woodpecker's `services:` may be a map by name, as here, or a list of `{name, image}`; `naqsha` reads both.

- `lint` takes a name in `services` that is one of the workflow's containers, with no extension.
- `lint` fails on a container that the ready step's `services` doesn't list, at the top or under `hints`: `test.yml: starts the service container database (image pgautoupgrade/pgautoupgrade:18-alpine), which its ready step's services don't list: add database under services, with its reason`.
  So a container can't be added without a reason.
  A container is listed by its name, so give it a name of lowercase letters, digits and hyphens.
- With no extension, `lint` fails on a bare name in `services` that is no container of the workflow.
- With an extension, a name that is both a container and a service the extension declares fails `lint`: rename the container.
- `lint` warns on a container's image with no fixed tag or digest, as it does for the ready step's [images](#programs-the-steps-run).
- `naqsha explain` shows each container with its image: `services database: the container pgautoupgrade/pgautoupgrade:18-alpine, which the workflow starts — The tests read and write Postgres.`
  One that `services` doesn't list is shown under the workflow, as one its ready step doesn't list.
  `--json` has the workflow's `containers`, each with its `name`, `image`, and whether `services` lists it (`listed`); a workflow with none has no `containers`.
- The extension isn't handed a container, by `explain` or by `ready`.

`ready` checks nothing for a container: Woodpecker starts it with the steps, after `ready`, so it only notes it.
The plugin has its settings, not the workflow's file, so it can't see the `services:` block.
It tells a container from a name the extension knows this way, and `lint` holds the map to it:
- with no extension, each bare name in `services` is a container;
- with an extension that says its [names](#the-names-it-knows), each bare name it doesn't declare is a container;
- with an extension that doesn't say its names, each bare name is handed to the extension, as before.

## A service named by its secret

Some services can't be written in the open: their address is itself a secret, such as a chat webhook's URL.
`services` names one by the secret that holds its address, `{secret: NAME}`, where `NAME` is one of the ready step's `secrets`:

```yaml
# .woodpecker/notify.yml, after OpenCloud's .woodpecker.star
steps:
  - name: ready
    image: naqsha
    settings:
      does: Posts the nightly run's result to the team's Rocket.Chat channel.
      services: [{secret: ROCKETCHAT_WEBHOOK}]
      secrets:
        ROCKETCHAT_WEBHOOK: {from_secret: rocketchat_talk_webhook}
      leaves: []
      why:
        secrets: {ROCKETCHAT_WEBHOOK: The notify step posts to the webhook.}
        services: {"secret:ROCKETCHAT_WEBHOOK": The steps post the result to Rocket.Chat.}
  - name: notify
    image: bash
    environment: {ROCKETCHAT_WEBHOOK: {from_secret: rocketchat_talk_webhook}}
    commands: ['curl -sS -d "{\"text\": \"nightly done\"}" "$${ROCKETCHAT_WEBHOOK}"']
```

Its reason is at `why.services."secret:NAME"`, and the map calls it `secret:NAME`.
- `ready` reads the address from the secret, and checks it answers as it does a URL: `ready: service secret:ROCKETCHAT_WEBHOOK: the address in ROCKETCHAT_WEBHOOK answers`.
  One that doesn't answer is missing: `ready: MISSING service secret:ROCKETCHAT_WEBHOOK: the address in ROCKETCHAT_WEBHOOK doesn't answer (HTTP 503)`.
  The address is never printed.
- A secret that is missing fails once, under `secrets`: the service is noted as not checked.
- An address that isn't an `http` or `https` URL, such as a proxy's `host:port`, is noted, not checked: `ready` can't ask it.
- `lint` fails on a secret that the ready step's `secrets` don't list: `notify.yml: its ready step's services names the secret ROCKETCHAT_WEBHOOK, which its secrets don't list: add ROCKETCHAT_WEBHOOK under secrets, with its from_secret, or fix the name`.
- It is no short name and no container: the extension isn't handed it, and the [names](#the-names-it-knows) and container rules leave it alone.
- `naqsha explain` shows it by its secret's name: `service secret:ROCKETCHAT_WEBHOOK: its address is in the secret ROCKETCHAT_WEBHOOK — The steps post the result to Rocket.Chat.`
  `--json` has it as it is written, under the ready step's `settings.services`, and its reason under `needs`.

Woodpecker hands the plugin a list with a map in it as JSON, so `{secret: NAME}` arrives whole.

## Images a workflow makes

An image that many steps start is one workflow's to build, and its spec is that workflow's to say, once, under `makes`:

```yaml
# .woodpecker/steps-image.yml
makes:
  images:
    steps:
      build: ci/steps/Dockerfile
      holds: {bazel: .bazelversion, jq: ci/steps/Dockerfile, uv: ci/steps/Dockerfile}
      lacks: [browsers, extra language runtimes]
      test: ci/steps/structure-test.yaml
      note: Close to GitHub's ubuntu-latest, pinned by digest.
```

```yaml
# .woodpecker/test.yml
images: [steps]
```

- `build`: the file it is built from.
- `holds`: each tool it holds, by the file that pins the tool's version, so the pin is written once, where it is kept.
- `lacks`: what it must not hold, kept out on purpose.
- `test`: a check of its contents that holds it to `holds` and `lacks`, such as a [container-structure-test](https://github.com/GoogleContainerTools/container-structure-test) file (`fileExistenceTests` with `shouldExist: false` for what it lacks, `commandTests` for a tool's version). Naqsha doesn't run it.
- `key`: the files whose content gives the image its name, such as `[ci/steps/Dockerfile, .bazelversion]`. While none of them changes, it is the same image, and it isn't built again. `lint` fails on one that isn't in the checkout, and `paths` counts each.
- `note`: plain sentences, for anything else.
- `builder`: the tools that may build it, in order, such as `[native, dagger]` or `[step:publish]`. See below.

### Which tool builds it

`builder` is the one part of `makes` the plugin checks.
The ready step tries each tool on the list in order and uses the first that works here:
- `native` is podman, else docker, on the machine and answering (`podman info`, `docker info`);
- `step:<name>` is a plugin step of the same workflow that builds it, such as `woodpeckerci/plugin-docker-buildx`: Woodpecker runs it after ready, so ready checks nothing for it;
- any other name, such as `dagger`, is the extension's to check: `<extension> builder <name>`.

Ready writes its choice to the settings file it hands to the steps after it (the settings' `to`, else `.naqsha/settings.json`), beside any `limits`, so the build step reads it and decides nothing itself:

```json
{"builders": {"steps": {"builder": "native", "program": "docker"}}}
```

A `step:<name>` it picks is written with no `program`: `{"builder": "step:publish"}`.
Ready can't see the workflow file, so the step's image is the map's to say, not the settings file's.
Its log says which tool it chose, and why the ones before it didn't work.
When no tool on the list works, ready fails, naming each and why, so Woodpecker starts no step after it.
With `[native, step:publish]`, native is picked when podman or docker answers, and the plugin step only when neither does.

Most projects build their images with a plugin step.
[Lemmy](https://github.com/LemmyNet/lemmy/blob/main/.woodpecker.yml) builds `dessalines/lemmy` with `woodpeckerci/plugin-docker-buildx`:

```yaml
steps:
  - name: ready
    image: naqsha
    settings:
      does: Publishes the release image.
      leaves: []
      makes:
        images:
          lemmy:
            build: docker/Dockerfile
            builder: [step:publish_release_docker_amd64]
  - name: publish_release_docker_amd64
    image: woodpeckerci/plugin-docker-buildx
    settings:
      repo: dessalines/lemmy
      dockerfile: docker/Dockerfile
      platforms: linux/amd64
```

`naqsha explain` shows the plugin as the builder:

```
  makes image lemmy: built from [docker/Dockerfile](docker/Dockerfile)
    built by the first that works here of: step:publish_release_docker_amd64 (ready picks it)
      step:publish_release_docker_amd64: built by the step publish_release_docker_amd64 (the plugin woodpeckerci/plugin-docker-buildx)
```

`naqsha lint` fails on a `step:<name>` that is no step after ready, on one that isn't a plugin step (a plugin step has `settings` and no `commands`), and on one whose `dockerfile` setting, when it has one, isn't the image's `build` file.
It needs no extension, and an extension needn't declare it.

`naqsha lint` fails on an image a step starts by a bare name that no workflow makes (in a workflow with no extension, which would know it), on an image made by more than one workflow, on a builder other than `native` in a workflow with no extension, and on a file `makes` names that isn't in the checkout.
With an extension that says its [names](#the-names-it-knows), it fails on an image or builder the extension doesn't declare.
`naqsha paths` counts each of those files.
The plugin notes an image given by a bare name with no extension, as one a workflow on the map makes; with an extension, the extension checks it, as before.

## Files and caches a workflow makes

Steps make more than images for other steps: a build's output, a cache of downloaded packages.
`makes` says each one under `files` or `caches`, by a name, and a ready step's `takes` names what its steps use.

[OpenCloud](https://github.com/opencloud-eu/opencloud/blob/main/.woodpecker.star) fills a cache with its PHP packages in a workflow of its own, its test workflows restore from it, and its `purge-cache` cron clears it:

```yaml
# .woodpecker/cache-php.yml: fills the cache
leaves: []
makes:
  caches:
    php-deps: {holds: {composer: composer.lock}, key: composer.lock, note: In the S3 bucket.}

# .woodpecker/test.yml: restores from it
takes: [php-deps]
programs:
  composer: {from: "cache:php-deps"}
why:
  takes: {php-deps: The tests run with the PHP packages the cache holds.}

# .woodpecker/purge-cache.yml: on a cron, clears it
leaves: []
cleans: [php-deps]
```

[Lemmy](https://github.com/LemmyNet/lemmy/blob/main/.woodpecker.yml)'s `cargo_build` step writes `target/lemmy_server`, and `check_diesel_schema`, a later step of the same workflow, runs it:

```yaml
makes:
  files:
    lemmy-server: {path: target/lemmy_server, step: cargo_build}
takes: [lemmy-server]
why:
  takes: {lemmy-server: check_diesel_schema runs the server cargo_build built.}
```

A file's spec:
- `path`: where it is, from the workspace's root. Optional.
- `step`: the step after ready that writes it. Optional.
- `holds`: each tool it holds, by the file that pins its version, as for an image. Optional.
- `note`: plain sentences. Optional.

A cache's spec:
- `holds`: each tool it holds, by the file that pins its version. A program from the cache (`from: cache:<name>`) is one it holds. Optional.
- `key`: what keys it: one file, such as a lock file, or a list of parts. Optional.
- `at`: where it lives: one of the ready step's `services`, or `agent`, the disk of the machine the steps run on. Optional.
- `cleaned-by`: `place` when the place it lives at clears it itself, such as a container engine's own garbage collection. Then no workflow needs to clean it. It needs `at`. Optional.
- `note`: plain sentences. Optional.

A cache saves time only while its key stays the same.
So the key names each thing whose change must empty the cache, and nothing else.
Each part of a list is one of these:

| Part | What it adds to the key |
| --- | --- |
| `go.sum` | The content of a file in the checkout |
| `web/` or `web/**/*.ts` | The content of every file in a folder (ending in `/`), or every file a glob matches (`**` crosses folders, `*` doesn't) |
| `.woodpecker.env#WEB_COMMITID` | The value of one `NAME=` line of a file that holds other values too |
| `commit` | The commit the run is for |
| `image:<name>` | The digest of an image a workflow makes, or one the extension [declares](#the-names-it-knows) |
| `program:<name>` | The pinned version of a program on the workflow's `programs` |

[OpenCloud](https://github.com/opencloud-eu/opencloud/blob/main/.woodpecker.star) keys one cache by every file in a folder, one by two lock files and a program's version, and one by the commit a line of an env file pins:

```yaml
makes:
  caches:
    web-build: {key: [services/web/], at: s3}
    php-deps: {key: [composer.lock, vendor-bin/behat/composer.lock, "program:php"], at: s3}
    web-tests: {key: [".woodpecker.env#WEB_COMMITID"], at: s3}
```

Here `s3` is one of the ready step's `services`.
A cache on the agent's disk that the container engine clears itself needs no cleaner:

```yaml
makes:
  caches:
    test-results:
      key: [go.sum, "image:steps", "program:go"]
      at: agent
      cleaned-by: place
```

A key part that changes on its own, such as the digest of an image that is built again each run, empties the cache each time.
The map shows it: the cache's key names the image, and the image's own `key` says what gives it its name.

Files and caches share one set of names, so `takes` names either.
Each name taken has its reason under `why.takes.<name>`, and a name may be a hint too.

A cache outlives the run, so it is a thing left: the workflow that makes it needs a [cleaner](#what-the-steps-leave-and-what-cleans-it), as if it were under its `leaves`.
A file lives in the workspace and goes with the run, so it needs none.

`naqsha lint` fails on:
- a name taken (`takes`), or a program's `from: cache:<name>`, that no workflow makes, unless the extension declares it under [`sources`](#the-names-it-knows); an extension that doesn't say its names keeps any
- a file or cache made by more than one workflow, or a name under both `files` and `caches`
- a program from a cache a workflow makes that the cache's `holds` doesn't list
- a file's `step` that no step after ready is
- a cache made that no workflow cleans, on a cron or itself, unless a workflow `keeps` it, or it has `cleaned-by: place` and an `at`
- a `holds` pin or a `key` file that isn't in the checkout
- a `key` folder or glob that matches no file in the checkout
- a `key` part `<file>#<NAME>` whose file has no `NAME=` line
- a `key` part `image:<name>` that no workflow makes and the extension doesn't declare, or `program:<name>` that isn't on the workflow's `programs`
- an `at` that is neither one of the ready step's `services` nor `agent`
- `cleaned-by: place` with no `at`

`naqsha paths` counts each `holds` pin, and each file, folder and glob a `key` names.

`ready` asks the extension `source cache <name>` for a name taken, or a program's cache, that the workflow doesn't make and the extension declares under `sources`.
It can't see another workflow's cache, so it notes a name taken that a workflow makes: `ready: note: takes php-deps: one a workflow on the map makes (makes.files or makes.caches), which ready can't see from here; not checked`.
One its own workflow makes is noted as made after ready.

`naqsha explain` shows what each workflow makes, and who takes it:

```
  makes cache php-deps, keyed by [composer.lock](composer.lock)
    holds composer, pinned in [composer.lock](composer.lock)
    In the S3 bucket.
    taken by: test
```

A key of many parts, and where a cache lives, read so:

```
  makes cache test-results, keyed by [go.sum](go.sum), the digest of image steps and the version of program go
    lives at agent, the disk of the machine the steps run on, which clears it itself
```

An image's `key` reads `named by the content of [ci/steps/Dockerfile](ci/steps/Dockerfile): the same image while none of them changes`.

and each name taken, with who makes it:

```
    takes php-deps: the cache cache-php makes — The tests run with the PHP packages the cache holds.
    takes lemmy-server: the file this workflow makes, written by step cargo_build — check_diesel_schema runs the server cargo_build built.
```

With `--json`, a ready step that makes files or caches has `makes`, by kind and name, each spec as it is written (its `key`, `at` and `cleaned-by` too) with `taken_by`, the workflows that take it.
An image's spec, with its `key`, is under the ready step's `settings.makes.images`.
One that takes any has `takes`, each with its `name`, whether it is a `hint`, and `made_by` (its `workflow` and `kind`, or `null`).

## Programs the steps run

A step runs programs it gets from somewhere: an image, the checkout, a download, or another program that fetches them.
`programs` says each one and where it comes from, so the map shows what a step downloads and which programs have a pinned version.
Neev's `lint` workflow runs the tools its steps' image holds, and ShellCheck, which Bazel fetches:

```yaml
programs:
  bazelisk:   {from: "image:steps"}
  bazel:      {from: "image:steps", pin: .bazelversion}
  bazel-diff: {from: "image:steps"}
  jq:         {from: "image:steps"}
  shellcheck: {from: bazel, pin: plugin/vendor/multitool.lock.json}
```

[Lemmy](https://github.com/LemmyNet/lemmy/blob/main/.woodpecker.yml) downloads `cargo-binstall` from its latest release, installs `typos` and `cargo-shear` with it, and gets `rustfmt` through `rustup`:

```yaml
programs:
  cargo-binstall: {from: "https://github.com/cargo-bins/cargo-binstall/releases/latest/download/cargo-binstall-x86_64-unknown-linux-musl.tgz"}
  typos:          {from: cargo-binstall}
  cargo-shear:    {from: cargo-binstall}
  rustup:         {from: "image:rustlang/rust:nightly"}
  rustfmt:        {from: rustup}
```

- `from`: where it comes from:
  - `image:<name>`, an image a workflow makes, by its bare name, or `image:<reference>`, with its registry, tag or digest;
  - `cache:<name>`, a cache a workflow [makes](#files-and-caches-a-workflow-makes), or one the extension declares under `sources`;
  - `checkout`, the checkout itself;
  - an `https://` URL it is downloaded from;
  - another program on the list that fetches it (`bazel`, `go`, `npm`, `apk`, `cargo-binstall`).
- `pin`: the file that pins its version, a path from the checkout's root. Optional.
- `fallback`: one `https://` site the same pinned version comes from when `from` doesn't answer. Only a program with a `pin` has one.
- `steps`: the steps that run it, by name. Optional: left out, any step may.
- `compiled`: `true` when the steps build it from source while they run (`go run`, `cargo install`). Optional; default `false`.

`steps` shows that several steps of one run each get the same program, where one download would do.
Lemmy's `cargo-binstall` is downloaded by three of its steps:

```yaml
programs:
  cargo-binstall: {from: "https://github.com/cargo-bins/cargo-binstall/releases/latest/download/cargo-binstall-x86_64-unknown-linux-musl.tgz", steps: [check_typos, cargo_shear, check_diesel_schema]}
```

`compiled` shows a program built each run that could come ready-made:

```yaml
programs:
  addlicense: {from: go, compiled: true}
```

Each program has its reason under `why.programs.<name>`, and a program may be a hint too.

The ready step checks a program from an `https://` URL answers, as it does a service.
When it doesn't and the program has a `fallback`, it checks the fallback, and its log says the fallback stood in, and why.
When neither answers, the program is missing.
A program from an image, the checkout or another program has nothing more to check when the steps run: `images` checks the images.
A program from an image by a bare name that the workflow doesn't make, and that the extension declares under [`images`](#the-names-it-knows), is the extension's to check: ready asks it `source image <name>`.

`naqsha lint` fails on:
- a `from` that names a program that isn't on the list (at the top or under `hints`)
- a `pin` that isn't in the checkout
- a program from an image a workflow makes (`image:<name>`) that the image's `holds` doesn't list, and the same for a cache (`cache:<name>`)
- a name in a program's `steps` that no step after ready has

It warns on a program with no `pin` (one from the checkout, an image or a cache has its version there), and on an image reference, in `images` or in a program's `from`, with no fixed tag or digest: no tag, or `latest`, `next`, `nightly` or `edge`.
So Lemmy's map, as it is, gets a warning for each program it fetches unpinned, and one for `rustlang/rust:nightly`.
These are warnings, so a project's first map doesn't fail on them; `naqsha lint --strict` fails on them.

`naqsha paths` counts each `pin` file.
`naqsha explain` shows each program with where it comes from, its pin, its fallback, whether it is built from source each run, and the steps that run it; with `--json`, they are under the ready step's `settings`.

### Programs started once a run

Some programs take long to start, such as a build tool that loads the whole project first.
A project may have one step run every check that needs such a program, so the run starts it only once.
`once` names those programs, each with its reason:

```yaml
once: [bazel]
why:
  once: {bazel: Bazel takes a minute to start, so one step runs every check that needs it.}
```

Each item is a program on the `programs` list, at the top or under `hints`.
It is a fact the map says, so the plugin checks nothing of it.
`naqsha explain` prints each on a line of its own: `once bazel: the steps of one run start it only once — Bazel takes a minute to start, …`.
With `--json`, it is under the ready step's `settings`.

`naqsha lint` fails on a `once` item that isn't on `programs`, and on one with no reason under `why.once`.

## Rules the steps keep

Some steps keep rules their needs don't say: they never push to `main`, a log never prints a secret.
`rules` says them on the map, each with what holds the steps to it:

```yaml
rules:
  - rule: The steps never push to main; they push only to their own branch.
    by: "tests/ci/no-main-push.bats: no step pushes to main"
  - rule: A step's log never prints a secret.
    by: none
```

`by` is a file from the checkout's root (a test, a check), with the name in it after `: `, or `none`.
A sentence with nothing behind it rots like a comment, so `naqsha lint` checks each file is there and each name is in it, and `explain` marks a rule `by: none` as kept by nothing: the map says which rules are only words.
`naqsha paths` counts each `by` file.
What an image must hold or lack is its spec's, under [`makes`](#images-a-workflow-makes), not a rule's.

## What a step runs

A step's command usually calls hand-written code that does the real work, through several layers.
`runs` says that chain, for each step by its name, so the map shows which code a step runs:

```yaml
runs:
  lint: ["plugin/bin/neev-ci: woodpecker step", "ci/step.sh: lint", ci/steps/]
```

Each hop is a file from the checkout's root, with the name it is called by in it after `: ` (a function, a subcommand), or a folder (ending in `/`) or a glob where the chain fans out.
A list of names that are only words would rot, so `naqsha lint` checks the chain holds:
- each file is in the checkout, and each name is in its file
- the step's commands name the first hop (its file's name, or its name); a plugin step has no commands, so its `image`'s name, without registry or tag, is the first hop's file name
- each hop's file names the next (its file's name, or its name), so a rename or a call rewired fails `lint`, not only a file taken away

A folder or a glob is only checked to match something, and the chain isn't followed through it.

`naqsha paths` counts each file `runs` names as the CI process's, and, with no `runs`, each word of a step's commands that is a file in the checkout.

## What a step sends to another machine

A step often only starts the work, and the work runs on another machine.
The step sends the checkout to a container engine, an image to a registry, or input files to remote runners.
What it sends, and how much of it, is a large part of what the step costs.
`moves` says it, for each step by its name:

```yaml
moves:
  test:
    - {what: repo, to: engine, sends: missing}
    - {what: "image:steps", to: engine, sends: missing}
    - {what: files, to: runners, sends: all}
```

- `what` is `repo`, `files` (the files the step's work reads), `image:<name>`, `cache:<name>`, or the project's own word.
- `to` is one of the ready step's `services`, at the top or under `hints` (a secret one as `secret:NAME`), or a place under its `reaches`, such as the registry a step pushes an image to.
- `sends` is `all`, the whole of it each run, or `missing`, only what the other side doesn't have yet.

It is a fact, like `runs`, so it has no reason under `why`, and the plugin checks nothing of it.
`naqsha explain` prints each move on its step's lines, and `explain --json` has `moves`.
`naqsha lint` fails on:
- a step name that no step after ready has
- a `to` that neither `services` nor `reaches` lists
- an `image:<name>` that no workflow makes, the ready step's `images` don't list, and its extension doesn't declare
- a `cache:<name>` that no workflow makes and its extension doesn't declare as a source

## What a workflow checks

`checks` says which checks the steps run, and on which files, so the map shows where each one runs and whether one runs twice:

```yaml
stage: pull-request
checks:
  shellcheck:
    does: Finds mistakes in shell scripts.
    step: lint
    tool: shellcheck
    via: [prek, bazel]
    files: changed
  markdown:
    does: Holds each Markdown file to one sentence per line.
    step: lint
    tool: markdownlint
    files: changed
    again: Two pull requests may edit the same file.
  build-files:
    does: Finds a BUILD file that doesn't match the code it describes.
    step: test
    tool: gazelle
    via: [bazel]
    files: every
    fix:
      command: tools/bazel-regenerate --push
      push: true
```

- `does`: what it finds, in one sentence.
- `step`: the step that runs it.
- `tool`: the program that does the work, so the same work under two names is seen. Where a program's subcommands do different work, name them: `go vet`, `go test`.
- `files`: which files it gets: `changed`, `reached` (the changed ones and what depends on them), `every`, or the project's own word for another scope.
- `via`: the tools it runs inside, the outermost first. Here prek starts Bazel, which starts ShellCheck. Each tool's own config file and options stay under `configs` and `options`, so `ready` checks the inner tool's config file as it does the outer one's.
- `options`: the project's own choices for the check, such as a mode, said on the map as they are.
- `otherwise`: what runs when the check can't.
- `again`: why it runs although the tool gets those files elsewhere too.
- `when`: when it runs, beyond its workflow's own `when` (see [below](#when-a-check-runs)).
- `stage`: the stages it runs at, when it runs at only some of its workflow's (see [below](#a-checks-own-stage)).
- `reuses`: the cache its results come from when what it reads didn't change, or `none` for a check that always runs (see [below](#a-checks-own-stage)).
- `fix`: when the step can also fix what the check finds, the `command` it runs in place of the check alone, which writes the fix; with `push: true` (default `false`), the step pushes what it changed to the branch as one commit. A check that fixes doesn't need a second workflow to run the tool again, and the map shows the one run.

All but the first four are optional, and so are `checks` and `stage`.

`stage` is one word, or a list of them when the workflow runs at more than one point: `stage: [pull-request, after-merge]`.

`naqsha explain --checks` prints every workflow's checks as one Markdown table: a row per check, by tool, and a column per `stage`, each cell with the files the check gets and the workflow (a workflow with several stages is in each of their columns); when a workflow lists `programs`, a column has each check's programs and where each comes from; when a check says a `fix`, a last column has each fix.
A workflow with checks and no `stage` has a column of its own.
With `--json`, it prints them as data, for a project to add to: each check's `programs` has each program with its `source` (`programs`, `runs`, `checkout`, or `null`).

`naqsha lint` fails on a check that names a step the workflow doesn't have, on a check's `stage` that isn't one of its workflow's, and on a `reuses` that names no cache.
It warns when one tool gets files that overlap twice before a merge, with no `again` on either check: in one workflow, or in two whose stages include `pull-request` or `merge-queue`. A check with a `fix` counts like any other.
A check in a workflow whose stages are both `pull-request` and `merge-queue` runs twice before a merge too, and is warned of unless it says `again`.
`every` overlaps any other files, and `changed` overlaps `reached`.
Two checks whose `when` says other values of one `label`, `title` or `cron` can't both run on one change, so they aren't a repeat; any other `when` still counts.
It is a warning as a merge queue runs some checks again on purpose: `naqsha lint --strict` fails on it, and on every other warning.

### When a check runs

A check may run only sometimes: on a pull request with a label, or when some files change.
`when` says so, so the map doesn't show it as running on every change.
Woodpecker's own `check-feature-docs` runs only on a pull request labelled `feature`:

```yaml
checks:
  feature-docs:
    does: Finds a feature with no docs.
    step: check-feature-docs
    tool: check-feature-docs.sh
    files: changed
    when: {label: feature}
```

Its step's own `when` says the same:

```yaml
  - name: check-feature-docs
    when:
      - event: pull_request
        evaluate: 'CI_COMMIT_PULL_REQUEST_LABELS contains "feature"'
```

Neev's `lint` checks the changed files, but every file when lint's own files change:

```yaml
checks:
  shellcheck:
    does: Finds mistakes in shell scripts.
    step: lint
    tool: shellcheck
    files: changed
    when: {every-files-when: [tests/lint/**, tests/run]}
```

`when` says one or more of these, and each must hold:

- `paths`: the globs one of which a change must touch.
- `label`: the label the pull request must have.
- `title`: text the pull request's title must hold.
- `cron`: the name of the cron that runs it.
- `every-files-when`: the globs that make it get every file in place of its `files`, when a change touches one.

`naqsha explain` says each check's condition on its line, `explain --checks` in its cell, beside its files and workflow, and `--json` carries it.

`naqsha lint` warns when a check's `paths` or `label` isn't in its step's own `when`, or in the workflow's:

- `paths`: a `path.include` each of whose globs is one of the check's `paths`;
- `label`: an `evaluate` that is `CI_COMMIT_PULL_REQUEST_LABELS contains "<label>"`, alone.

Where it can't read the `when` clearly, it doesn't warn: an item that isn't a map, an `evaluate` of `CI_PIPELINE_FILES` for `paths`, or an `evaluate` of the labels in any other form for a `label`.
`title`, `cron` and `every-files-when` are said on the map, and not checked.

### Stages and events

`naqsha lint` warns when a workflow's `stage` and the events of its `when` don't match: an event at a stage the workflow doesn't say, or a stage no event runs it at.
It reads each event as at these stages:

| Event in `when` | Stage |
| --- | --- |
| `pull_request` | `pull-request`, and `merge-queue`, as a merge queue opens a pull request too |
| `pull_request` with an `evaluate` that says only that the branch is a merge-queue branch, such as `CI_COMMIT_SOURCE_BRANCH startsWith "mergify/merge-queue/"` | `merge-queue` |
| `pull_request` with an `evaluate` that says only that the branch isn't one, such as `not (CI_COMMIT_SOURCE_BRANCH startsWith "mergify/merge-queue/")` | `pull-request` |
| `push` to a merge-queue branch (`branch: gh-readonly-queue/*`) | `merge-queue` |
| `push` to the default branch (`branch: main`, `master` or `${CI_REPO_DEFAULT_BRANCH}`) | `after-merge` |
| `cron` | `nightly` |

A merge-queue branch is one whose name has `merge-queue`, `merge_queue` or `gh-readonly-queue` in it.
`tag`, `manual`, `deployment` and other events are at no stage, and aren't checked.
A stage that is the project's own word isn't checked, and a workflow with one isn't warned of for an event its other stages don't cover, as its own word may.
Where it can't tell, it doesn't warn: a workflow with no `when`, a `when` with no event, an `evaluate` that says more than the branch, or a `push` to any branch or to another one.

### A check's own stage

A workflow may run at several stages, and each of its checks at only one of them.
A check's `stage` says the stages it runs at: one word or a list, each one of its workflow's stages.
Left out, the check runs at each of its workflow's stages.

```yaml
stage: [pull-request, nightly]
checks:
  format: {does: Finds code that isn't formatted., step: cargo_fmt, tool: rustfmt, files: every, stage: pull-request}
```

`explain --checks` puts such a check only in its own stages' columns.
The warning on a check that repeats counts it only at its own stages, so a check that runs only `nightly` doesn't repeat one that runs on a pull request.
`naqsha explain` adds `only at pull-request` to the check's line.

A check's `reuses` says where its results come from when nothing it reads changed:

```yaml
checks:
  unit: {does: Runs the unit tests., step: test, tool: go test, files: reached, reuses: test-results}
  live: {does: Calls the real service., step: test, tool: go test, files: every, reuses: none}
```

It names a cache a workflow [makes](#files-and-caches-a-workflow-makes), a name its ready step takes, or a source its extension declares; `none` says the check always runs.
`naqsha explain` says it on the check's line, and `explain --checks` in its cell: `reuses test-results`, or `always runs`.
`naqsha lint` fails on a `reuses` that names none of these; an extension that doesn't say its names keeps any.

With `--json`, a check has its `stage` and `reuses`; a check with a stage of its own has its workflow's as `workflow_stage`.

### Where a check's programs come from

A check runs programs: its `tool`, whose first word is the program (`go vet` runs `go`), and each one in its `via`.
The map says where each comes from once, under [`programs`](#programs-the-steps-run), as several checks may share one.
Neev's `lint` workflow runs 20 checks, all inside prek, and Bazel fetches prek and most of the tools it starts.
With its programs written out:

```yaml
programs:
  bazelisk:          {from: "image:steps"}
  bazel:             {from: "image:steps", pin: .bazelversion}
  prek:              {from: bazel, pin: plugin/vendor/multitool.lock.json}
  shellcheck:        {from: bazel, pin: plugin/vendor/multitool.lock.json}
  shfmt:             {from: bazel, pin: plugin/vendor/multitool.lock.json}
  actionlint:        {from: bazel, pin: plugin/vendor/multitool.lock.json}
  woodpecker-cli:    {from: bazel, pin: plugin/vendor/multitool.lock.json}
  gitleaks:          {from: bazel, pin: plugin/vendor/multitool.lock.json}
  markdownlint-cli2: {from: bazel, pin: tests/lint/markdown/pnpm-lock.yaml}
  claude:            {from: bazel, pin: tests/lint/plugin/pnpm-lock.yaml}
  jq:                {from: bazel, pin: MODULE.bazel}
  schema_check:      {from: checkout}
  registered_check:  {from: checkout}
checks:
  shellcheck: {does: Finds mistakes in shell scripts., step: lint, tool: shellcheck, via: [prek], files: changed}
  json:       {does: Finds JSON files that don't parse., step: lint, tool: jq, via: [prek], files: changed}
  portable:   {does: Finds options only the GNU tools have., step: lint, tool: check-portable, via: [prek], files: changed}
  config:     {does: Finds wrong settings in each .kit/config.json., step: lint, tool: schema_check, via: [prek], files: changed}
  decisions:  {does: Finds a decision file that breaks the rules., step: lint, tool: neev-adr check --files, via: [prek], files: changed}
  plugin:     {does: Finds a plugin file Claude Code won't take., step: lint, tool: claude plugin validate, via: [prek], files: changed}
  secrets:    {does: Finds secrets in the PR's own commits., step: lint, tool: gitleaks, files: commits}
```

The checks run the `jq` Bazel pins, not the image's, so `jq` comes from `bazel` here.
`schema_check` is a shell function in the checkout, so it comes from `checkout`.
A check's own script needs no line: `check-portable` is `tests/helpers/check-portable`, and `neev-adr` is `plugin/bin/neev-adr`, files in the checkout.

A check's program is accounted for when it is:
- under `programs`, at the top or under `hints`;
- a file in the checkout: a path from its root, or a bare name that is a file at the root or one git tracks anywhere (`git ls-files`);
- a file its step's [`runs`](#what-a-step-runs) names, by its path or its file name.

`naqsha lint` warns on each other one, naming the workflow, the check and the program, so the map can't show a step that fetches nothing while its checks fetch many programs.
It is a warning, so each map that has `checks` doesn't fail at once; `naqsha lint --strict` fails on it.

### Handing the steps their checks

The ready step hands `checks` and `stage` to the steps after it, in the file it writes the settings to (the settings' `to`, else `.naqsha/settings.json`), beside `limits` and `builders`:

```json
{
  "stage": ["pull-request"],
  "checks": {
    "shellcheck": {"does": "Finds mistakes in shell scripts.", "step": "lint", "tool": "shellcheck", "via": ["prek", "bazel"], "files": "changed"},
    "markdown": {"does": "Holds each Markdown file to one sentence per line.", "step": "lint", "tool": "markdownlint", "files": "changed", "again": "Two pull requests may edit the same file."}
  }
}
```

- `checks` is as the map says it, by name, with `list` added to each check it can give one.
- `stage` is always a list, of one word too.
- A workflow that says neither is handed neither, and no file is written for it.
- The ready step checks nothing of them.

So a step takes what to run from the map, and doesn't decide it again in a script:

```bash
jq -r '.checks | to_entries[] | select(.value.step == "lint") | .key' .naqsha/settings.json   # the checks step lint runs
jq -r '.checks.shellcheck.files' .naqsha/settings.json                                        # the files one of them gets
```

`list` is the files a check gets this run, so a step doesn't work them out in a script of its own:

| The check's `files` | Its `list` |
| --- | --- |
| `changed` | The paths in Woodpecker's `CI_PIPELINE_FILES` that are still in the checkout, so a file the change deleted isn't in it |
| `changed`, when Woodpecker gives no list of changed files (another event, or too many files) | `null`: every file |
| `changed`, when a changed path matches one of the check's [`every-files-when`](#when-a-check-runs) globs | `null`: every file |
| `every` | `null`: every file |
| Any other word, such as `reached` | No `list`: only the project knows those files |

When `list` is `null`, the ready step's log says why.
A step reads the list, and checks only those files:

```bash
jq -r '.checks.shellcheck.list // empty | .[]' .naqsha/settings.json
```

That prints nothing both for an empty list and for `null`, so a step tells them apart with `jq '.checks.shellcheck.list'`.
An empty list means the change left no file for the check: the step then passes at once, having checked nothing.
`null` means every file.
The step's own tool picks the files it reads, such as only the `.sh` ones.

A step under a build tool with a cache, such as Bazel, reads `checks` outside it: the script that starts the tool reads them, and turns them into the tool's targets and options.
The settings file must not be an input of a cached action.
If it were, each edit to the map, a reworded `does` too, would throw the cached results away.

A project whose tool has its own list of checks, such as a pre-commit or prek config, keeps that list: the tool needs it, and Naqsha doesn't read it.
A check's name is then in both, and [`naqsha ran`](#comparing-the-checks-with-what-ran) fails when the two lists differ.

### Comparing the checks with what ran

`checks` is what someone wrote.
`naqsha ran` holds it to what the steps ran, so the map can't go out of date.

The steps write a report: a line for each check, its fields separated by tabs.

| Line | What it says |
| --- | --- |
| `ran<TAB><check>` | The check ran, whatever it found. A third field may say what it ran on, for whoever reads the log; it isn't compared |
| `skipped<TAB><check><TAB><why>` | The check didn't run this time, and why. A skip with no reason isn't counted |

A `ran` line can say more, each as a field of its own after the check's name, in any order:

| Field | What it says |
| --- | --- |
| `seconds=<n>` | How long the check took, in seconds |
| `cache=hit` or `cache=miss` | Whether it used a cached result |
| `result=pass` or `result=fail` | Whether it found nothing, or something |

Each is optional, and a line without them reads as before.
`naqsha ran` prints them after the check: `shellcheck ran on 12 scripts (40 s, cache miss, result pass)`.
[`naqsha practices`](#practices-the-same-work-for-less) reads them, to judge the practices that need what ran.

```yaml
  - name: lint
    image: bash
    commands:
      - ci/lint.sh
      - naqsha ran .naqsha/ran.tsv --step lint
```

Here `ci/lint.sh` adds a line for each check as it goes:

```bash
printf 'ran\tshellcheck\t12 scripts\n' >>.naqsha/ran.tsv
printf 'skipped\tmarkdown\tno Markdown file changed\n' >>.naqsha/ran.tsv
```

`naqsha ran <file>` prints a line for each check.
It exits 1, naming each one, on:

- a check that ran and isn't on the map;
- a check on the map that neither ran nor was said to be skipped.

Had the step above also run `gitleaks`, which its map doesn't list, it would print:

```text
naqsha ran: markdown was skipped: no Markdown file changed
naqsha ran: shellcheck ran on 12 scripts
naqsha ran: gitleaks ran and isn't on the map: add it to the ready step's checks, or stop running it
naqsha ran: what ran isn't what the map says: 1 to fix (.naqsha/ran.tsv against step lint's checks in .naqsha/settings.json)
```

It exits 2 for a report line that is neither `ran` nor `skipped` with a check's name, and for a settings file it can't read.
A report that isn't there says nothing ran.
A check said to be skipped that isn't on the map is only noted.

The checks it compares the report with:

- With no option, the ones the ready step handed over: `checks` in `.naqsha/settings.json`, in the workspace. They are the running workflow's, so the command needs no workflow's name, and only `jq`.
- `--settings <file>`: the ones in that settings file, such as the one the settings' `to` names.
- `--workflow <name> [<dir>]`: the ones that workflow's file says, read from `<dir>` (default `.woodpecker`) with `yq`, for a run that has no settings file.
- `--step <name>`: only the checks whose `step` is `<name>`. The report is then that step's alone, and a check in it that the map gives another step fails it. Without `--step`, one report holds every step's checks, and the workflow's last step compares it.

When a workflow's [`only`](#running-only-when-a-condition-holds) condition doesn't hold, the ready step hands over `skip` and no checks, and the steps pass without their work.
`naqsha ran` then compares nothing, and passes.

Nothing checks a `fix`'s command, or which files a check got.

## Limits

Woodpecker has no time limit for one step, only the server's for a whole pipeline.
So a step's limit goes on the map, beside what it takes:

```yaml
uses: {engine: 4}
limits: {time: {lint: 30m, test: 1h30m}}   # or {time: 30m} for each step
why:
  limits: {time: a hung step must not hold the engine.}
```

The ready step hands the limits to the steps after it, in the file it writes the settings to (the settings' `to`, else `.naqsha/settings.json`), under `limits`, in seconds:

```json
{"ci.engine": "ssh://box", "limits": {"time": {"lint": 1800, "test": 5400}}}
```

A step runner reads its limit there (`jq '.limits.time.lint' .naqsha/settings.json`), so the number isn't written again on its command line.
Naqsha doesn't stop a step itself: the runner the step starts keeps to it.
A step keeps to its limits or doesn't, so `limits` isn't a hint.

## What the steps leave, and what cleans it

Steps make things that outlive the run: a cache volume, build outputs on the agent, an image published under a new tag, a log.
Left alone, they pile up until a disk or a registry is full.
So every ready step says what its steps leave (`leaves`, `[]` when nothing), and each thing left has a workflow that clears it (`cleans`):

```yaml
# .woodpecker/build.yml: leaves the cache, and clears its scratch folder itself
leaves: [build-cache, scratch]
cleans: [scratch]

# .woodpecker/prune.yml: on a cron, clears what the others leave
when:
  - event: cron
    cron: nightly
...
      leaves: []
      cleans: [build-cache]
```

`naqsha lint` fails on:
- a ready step without `leaves`
- a thing left that no workflow cleans
- a thing left that only other workflows clean, none of them on a `cron` event, so nothing clears it on a schedule
- a thing cleaned that no workflow leaves, so a cleaner doesn't outlive what it was for

A cache a workflow `makes` that the place it lives at clears itself (`at` with `cleaned-by: place`) needs no workflow that cleans it (see [files and caches](#files-and-caches-a-workflow-makes)).

A cache a workflow [makes](#files-and-caches-a-workflow-makes) (`makes.caches`) is left by it, whether `leaves` lists it or not.

Some things are meant to stay: a release, a version published where it can't be deleted, a pushed tag.
The ready step lists them under `keeps`, and nothing has to clean them:

```yaml
# .woodpecker/release.yml: publishes the release and its tag, for good
leaves: []
keeps: [release, version-tag]
why:
  keeps:
    release: Each release stays published for its users.
    version-tag: The tag marks the commit each release was built from.
```

`naqsha explain` shows each kept thing on its own line, apart from what is left.
`naqsha lint` fails on:
- a workflow that cleans a thing some workflow keeps
- a name that one workflow leaves and another (or the same) keeps: a thing is either cleaned or kept

A thing is the same thing in every workflow by its name. Each one, left, kept or cleaned, has its reason under `why`, as any need does.

## Where the steps reach

A step with a token can read or write somewhere else: push to a repo, publish an image or a package.
The ready step lists each place under `reaches`, with its `access` (`read` or `write`) and its `token`, the variable of one of its `secrets`.
A repo the steps read at a pinned commit has its [`pin`](#a-repo-the-steps-read-at-a-pin).
So the map shows every step that can publish, and where.

```yaml
# .woodpecker/release.yml, after Lemmy's
secrets:
  GH_TOKEN: {from_secret: github_token}
  DOCKER_PASSWORD: {from_secret: docker_password}
  CARGO_API_TOKEN: {from_secret: cargo_api_token}
reaches:
  self: {access: write, token: GH_TOKEN}
  docker.io/dessalines/lemmy: {access: write, token: DOCKER_PASSWORD}
  crates.io/lemmy_server: {access: write, token: CARGO_API_TOKEN}
  .kit/repos.env#E2E_REPO: {access: read, token: GH_TOKEN}
why:
  reaches:
    self: The release step pushes the tag and makes the GitHub release.
    docker.io/dessalines/lemmy: The release step pushes the image.
    crates.io/lemmy_server: The release step publishes the crate.
    .kit/repos.env#E2E_REPO: The tests read the repo they run against.
```

A place is named by where it is:
- `self`: this repo, the one Woodpecker runs for (`CI_REPO`)
- a git repo: `github.com/<owner>/<repo>`, or another forge's host and path
- an image repository: `docker.io/<namespace>/<name>`, `ghcr.io/...`, `quay.io/...`
- a package: `crates.io/<name>`, `npmjs.com/<name>`, or any index's host and path
- `<file>#<NAME>`: the repo that the `NAME=<owner>/<repo>` line of a file in the checkout names

The plugin asks GitHub's API about each repo on GitHub, with its token: the token must reach the repo, and push to it for `write`.
`self` is on GitHub when Woodpecker's `CI_FORGE_URL` (else `CI_REPO_URL`) is on `github.com`, or with neither, when `CI_FORGE_TYPE` is `github`.
A `<file>#<NAME>` repo is taken to be on GitHub.
A token that can only read a repo the steps write to is missing, with its fix.
A token whose secret is missing fails once, under `secrets`: the place is noted as not checked.
Any other place is handed to the extension, under `reaches` in what its `check` reads; with no extension, it is noted as one nobody here checks.
No token is printed.

`naqsha explain` lists each place with its access and token; `--json` has them under the ready step's `settings.reaches`, each with its reason under `needs`.
`naqsha paths` counts the file of each `<file>#<NAME>` place.
`naqsha lint` fails on:
- a `token` that the ready step's `secrets` don't list
- a `<file>#<NAME>` place whose file isn't in the checkout, or has no `NAME=` line
- a `<file>#<NAME>` place in a workflow with no clone: name the repo as `github.com/<owner>/<repo>` there
- a [`pin`](#a-repo-the-steps-read-at-a-pin) that isn't in the checkout, or is in a workflow with no clone

### A repo the steps read at a pin

Some steps read another repo at a commit a file in the checkout pins: a git submodule, or a repo fetched at a commit.
That place has a `pin`, the file that pins it.
A public repo the steps only read needs no `token`; writing always needs one.

```yaml
# Lemmy's translations are a git submodule, pinned in .gitmodules and the commit it records.
reaches:
  github.com/LemmyNet/lemmy-translations: {access: read, pin: .gitmodules}
why:
  reaches:
    github.com/LemmyNet/lemmy-translations: The build reads the translations.
```

```yaml
# OpenCloud's UI tests fetch the web repo's test runner at the commit WEB_COMMITID pins in .woodpecker.env.
reaches:
  github.com/opencloud-eu/web: {access: read, pin: .woodpecker.env}
why:
  reaches:
    github.com/opencloud-eu/web: The UI tests run its test runner.
```

The plugin asks GitHub's API about a repo with no token without one: it must answer 200, so anyone can read it.
A 404 is missing: the repo is private, or isn't there.
GitHub limits how often it is asked without a token, so a 403 or 429 is missing too, with its fix.

`naqsha explain` shows each place with its pin, and with no token when it has none; `--json` has `pin` under `settings.reaches`.
`naqsha paths` counts each `pin`.
`naqsha lint` fails on a `pin` that isn't in the checkout, and on one in a workflow with no clone.
It warns on a `pin` that doesn't name the repo: the file has no mention of the repo's name (its path's last part), in any case.
So `.gitmodules`' `url` line names `lemmy-translations`, and `WEB_COMMITID` names `web`.

Neev's `repos` kind maps to `reaches` one to one: each key (`self`, `<file>#<NAME>`) and value (`access`, `token`) stays as it is.

## Running only when the CI process changes

A check that takes long and whose answer changes only when CI does (an engine call, the images' digests) needn't run on every change.
Give it a workflow of its own, whose `ready` step says `trigger: ci-changes`, and let Woodpecker choose when it runs, with its own `when: path:` condition:

```yaml
when:
  - event: [push, pull_request]
    path:
      include: [.bazelrc, .dagger/modules/neev-ci/**, .woodpecker/**, ci/steps/**, dagger.lock, tools/ci-needs]
  - event: [cron, manual]
steps:
  - name: ready
    image: naqsha
    settings:
      does: Checks the images and caches every workflow's steps use.
      trigger: ci-changes
      ...
```

`naqsha paths` prints the CI process's paths, from the map, as Woodpecker's globs:
- the workflows' folder, `.woodpecker/**`
- each file a ready step's needs or hints name: `configs`, `files`, each program's `pin`, and the `settings`' `file` and `schema`; a folder as all in it, a name with `*`, `?`, `[` or `{` escaped
- each word of a step's commands that is a file in the checkout, and each file, folder or glob its ready step's `runs` names
- each word of an extension's command that is a file in the checkout, and the paths the extension prints for `paths` (see below)

It is every workflow's, together: a change to any workflow's needs is a change to the CI process.
`naqsha paths --write` sets them as `path.include` of each `push` and `pull_request` event of each `trigger: ci-changes` workflow (one without such an event gets one, and one with no `when` also gets `cron` and `manual`).
`naqsha lint` fails when they aren't the same, naming what the list lacks and what it names that isn't the CI process's.
So a need added or taken off, without its path, is caught before it merges.

Woodpecker decides before the pipeline starts, so a change that touches none of them starts nothing; its other events (a `cron` for a nightly run) run it as they are.
When Woodpecker has no list of the changed files, it runs the workflow anyway (its `on_empty`).

`naqsha touches [<dir>] [<path>...]` says the same for a list of changed paths (else Woodpecker's `CI_PIPELINE_FILES`): it exits 0 and names each path that is the CI process's, else 1; for a script, or to try it.

## Running only when its own files change

Most workflows needn't run when any part of CI changes, only when what they themselves use does: the workflow that builds an image, when the image's files or its build script change.
Its `ready` step says `trigger: own-changes`, and its file list comes from its own needs, with `naqsha paths <workflow>`:
- its own file, `.woodpecker/<workflow>.yml`, so a change to the workflow runs it
- each file its needs or hints name: `configs`, `files`, each program's `pin`, and the `settings`' `file` and `schema`
- each file its `makes` names: each image's `build`, `test` and the file each tool it `holds` is pinned in
- each `by` file of its `rules`
- each word of its steps' commands that is a file in the checkout, and each file, folder or glob its `runs` names
- each word of its extension's command that is a file in the checkout, and the paths the extension prints for `paths`

These are the same sources as the CI process's paths, from this workflow alone; none is left out.

```yaml
# .woodpecker/tools-image.yml
when:
  - event: [push, pull_request]
    path:
      include: [.woodpecker/tools-image.yml, ci/executor-image.sh, ci/executor/Dockerfile, ci/executor/tools.lock, executor_image.py]
steps:
  - name: ready
    image: naqsha
    settings:
      does: Builds the tools image.
      trigger: own-changes
      makes:
        images:
          tools: {build: ci/executor/Dockerfile, holds: {crane: ci/executor/tools.lock}}
      runs: {build: [ci/executor-image.sh, executor_image.py]}
      ...
```

`naqsha paths --write` sets it, as for `ci-changes` (`naqsha paths <workflow> --write` writes only that workflow), and `naqsha lint` fails when it isn't the same, naming what the list lacks and what it names that none of its needs do.
A file an image's build reads that the map doesn't name (one its Dockerfile copies in, say) isn't counted: name it in `files`, or `holds`, so the map knows it.

A file list written by hand is a choice: say so with `trigger: by-hand`.
`naqsha lint` warns on a `path.include` in a workflow whose `ready` step says no `trigger`, as nothing checks that list against what the steps use; the warning doesn't fail it.

`naqsha explain` says when every workflow runs, with a `ready` step or none: each `when` item's events, its branch, and for a push or pull request its file list (or every change), then where the list comes from.
`naqsha explain --json` gives each workflow's `trigger` and `when`: a list of `{events, on_change, branch, paths, exclude}`, `events` null for every event and `paths` null for every change.

## Handing the steps their settings

A ready step can hand the steps after it the settings they read, so none of them opens the project's config file itself.

```yaml
settings:
  file: .kit/config.json            # a JSON object, in the checkout
  schema: config.schema.json        # optional: its JSON Schema, whose defaults fill a missing key
  keys: [ci.engine, ci.bazel, repo] # dotted paths into the file
  to: .naqsha/settings.json         # optional; this is the default
```

The plugin looks up each key in the file, and else the `default` the schema gives it, found down its `properties` and through local `$ref`s.
A key with neither is missing, and the step fails naming it.
When each has a value, they are written to `to`, a path inside the workspace, as one JSON object by key:

```json
{"ci.engine": "ssh://box", "ci.bazel": {"jobs": 8}, "repo": "owner/name"}
```

Woodpecker's steps share the workspace, so each step after ready reads its values there (`jq -r '.["ci.engine"]' .naqsha/settings.json`).
Naqsha keeps nothing itself: the config file stays the one source of the values, and the file is made anew each run.
Add `.naqsha/` to `.gitignore`.

The same file holds what else the ready step hands over, each under its own key: [`limits`](#limits), [`builders`](#which-tool-builds-it), [`checks` and `stage`](#handing-the-steps-their-checks), and [`skip`](#running-only-when-a-condition-holds).

## Running only when a condition holds

A workflow can do its work only when a condition holds, such as a nightly that has nothing new to check.
`only` names the condition, one the extension [declares](#the-names-it-knows) under `only`.
Neev's nightlies run only when `main` has a commit their last passed run didn't check:

```yaml
# .woodpecker/nightly-shellcheck.yml, after Neev's
when:
  - event: cron
    cron: nightly
steps:
  - name: ready
    image: naqsha
    settings:
      does: Runs ShellCheck on every script once each night.
      extension: plugin/bin/neev-ci woodpecker needs
      only: main-changed
      leaves: []
      why:
        only: "Running the nightly again on the tree it already passed finds nothing new."
  - name: shellcheck
    image: bash
    commands:
      - |
        if [ "$(jq -r '.skip // false' .naqsha/settings.json)" = true ]; then
          echo "skipped: ready says the condition doesn't hold"; exit 0
        fi
      - ci/shellcheck.sh
```

The ready step checks the condition before anything else, by asking the extension `only main-changed`.
- When it holds, the log says so, `"skip": false` is written to the settings file, and the needs are checked as always.
- When it doesn't, the log says why, `"skip": true` is written to the settings file, nothing else is checked, and the ready step passes.
  The steps after it read `skip` and pass without their work.
- When the extension can't say (any other exit), or doesn't declare the name, or there is no extension, the log notes it, and the steps do their work.
  A run that does its work for nothing costs time; one that skips its work for nothing hides a fault.

The settings file is the `settings`' `to`, else `.naqsha/settings.json`, beside `limits` and `builders`.
A step reads it with `jq -r '.skip // false'`.
A workflow that skips its work is handed no [`checks`](#handing-the-steps-their-checks).

`naqsha lint` fails on a name the extension doesn't declare under `only`, and on `only` with no extension, as nothing would check it.
`naqsha explain` shows the condition with the extension's sentence for it, and `--json` has it under the ready step's `names.only`.
With an extension that doesn't say its names (`names`), `only` is handed to its `check` as one of its own kinds, as before.

### A condition for one step

A workflow often has one step with nothing to do while the others do their work.
`only` may be a map instead, by step name, each step with its condition:

```yaml
steps:
  - name: ready
    image: naqsha
    settings:
      does: Fixes merge conflicts, runs the tests, and builds their report.
      extension: ci/needs
      only: {conflicts: has-conflicts, report: tests-ran}
      why:
        only:
          conflicts: A change with no conflict has nothing to fix.
          report: With no test run there is nothing to report.
  - name: conflicts
    image: bash
    commands:
      - |
        if [ "$(jq -r '.skips.conflicts // false' .naqsha/settings.json)" = true ]; then
          echo "skipped: ready says there is no conflict"; exit 0
        fi
      - ci/fix-conflicts.sh
```

The ready step asks the extension once for each condition, and writes each step's answer under `skips`, by step name, beside `skip`:

```json
{"skip": false, "skips": {"conflicts": true, "report": false}}
```

- A step's answer is `true` when its condition doesn't hold: the step reads it and passes without its work.
- It is `false` when the condition holds, or when ready can't tell (as for the one-name form), which the log notes: the step does its work.
- The ready step still checks every need, as the other steps do their work.
- Woodpecker still starts the step: it reads its answer and passes.

`naqsha lint` fails on a step name no step after ready has, on a condition the extension doesn't declare, on a condition with no extension, and on a step with no reason under `why.only.<step>`.
`naqsha explain` shows each step's condition with the extension's sentence for it, and `--json` has the conditions under the ready step's `names.only`.

## An extension

An extension adds kinds of need of its own.
It is a command, named in the `extension` setting and run from the checkout's root, with one word after it:

| Word | What it does |
| --- | --- |
| `schema` | Prints a JSON object whose `properties` are its kinds; they join the schema's kinds, at the top and under `hints`. A kind the schema has itself, such as `only`, keeps the schema's definition |
| `check` | Reads `{"needs": {...}, "hints": {...}}` on stdin (its kinds, the services and images given by a bare name but the workflow's [service containers](#service-containers), and the places under `reaches` that aren't on GitHub), with each secret in its environment under its name; prints a line each, and exits 1 when one is missing, 2 for one it can't read |
| `explain` | Reads the same, and prints a line each for the map |
| `paths` | Optional: prints the paths, a line each, as globs, that the CI process depends on and only it knows (its own module, a lock file, the image's files); a folder ending in `/` stands for all in it. An extension that doesn't know the word names none |
| `builder <name>` | Optional: whether the tool `<name>`, on an image's `builder` list, can build images here, with each secret in its environment; exits 0 when it can, 1 when it can't, with a line saying why. Any other exit counts as can't |
| `names` | Optional: prints one JSON object of the short names it knows, by where they are used, each with one sentence (see below). An extension that doesn't know the word takes any short name, as before, and `lint` notes it once |
| `only <name>` | Optional: whether the condition `<name>`, which a ready step's [`only`](#running-only-when-a-condition-holds) names and `names` declares under `only`, holds, with each secret in its environment. Exits 0 when it does, 1 when it doesn't, with a line saying why; any other exit is only noted, and the steps do their work |
| `practices` | Optional: prints a JSON list of its own [practices](#practices-the-same-work-for-less), each in the same form as Naqsha's: `{name, says, cost, reads, rule}`. `naqsha practices` and `lint` hold them against the map with the rest. An extension that doesn't know the word adds none |
| `source <kind> <name>` | Optional: whether a source only it knows is there, with each secret in its environment: a program from `image:<name>` that the workflow doesn't make and `names` declares under `images` (`source image <name>`); a name taken, or a program from `cache:<name>`, that the workflow doesn't make and `names` declares under `sources` (`source cache <name>`). Exits 0 when it is there, 1 when it isn't, with a line saying why; any other exit is only noted |

### The names it knows

A short name, such as `engine` in `services: [engine]`, means something only to the extension.
`<extension> names` says each one, by where it is used, with one sentence on what it is.
Neev's would be:

```json
{
  "services": {
    "engine":     "CI's Dagger engine, at ci.engine",
    "github":     "GitHub's API, with gh signed in",
    "registry":   "the registry CI's images are pushed to",
    "signoz":     "SigNoz, which takes the steps' traces",
    "buildbuddy": "BuildBuddy, Bazel's remote cache and runners"
  },
  "images":   {},
  "builders": {
    "dagger": "Dagger's own build, on CI's engine",
    "podman": "podman on CI's engine's machine",
    "docker": "docker on CI's engine's machine"
  },
  "sources":  {},
  "only":     {"main-changed": "a nightly runs only when main has a commit its last passed run didn't check"}
}
```

- `services`: a service given by a bare name.
- `images`: an image given by a bare name, or a program's `from: image:<name>`, that no workflow makes.
- `builders`: a tool on an image's `builder` list, but `native` and a `step:<name>`.
- `sources`: a cache, by a name a ready step's `takes` or a program's `from: cache:<name>` gives, that no workflow makes.
- `only`: a condition a ready step's [`only`](#running-only-when-a-condition-holds) names.

Any other place is left out.

`naqsha lint` asks each extension once, from the checkout's root.
It fails on a short name the extension doesn't declare in that place, naming the place and the names it does declare.
So `services: [enginee]` fails at `lint`, not when the step runs.
An image a workflow makes needs no declaring.
`naqsha explain` says each short name's sentence where the name is on the map, and `--json` has them under the ready step's `names`, by place, for the names it uses.
The ready step still hands each short name to the extension to check (`check`, `builder <name>`), and asks it `source image <name>` for a program from an image it declares, `source cache <name>` for a source it declares, and `only <name>` for the condition `only` names.

## Tasks no agent can take

Woodpecker gives a workflow's tasks to an agent whose labels match the task's labels: each label the workflow sets (`labels:`, and its `platform`) must be one the agent offers, with the same value or `*`.
An agent offers its own labels (`WOODPECKER_AGENT_LABELS`), its `platform`, `backend` and `hostname`, and `repo=*` and `org-id=*` unless it says otherwise.
A task no agent can take waits in the queue for ever: Woodpecker has no time limit on a task that hasn't started.
So when a workflow's labels change, or an agent's, the tasks already queued with the old labels stay there.

`naqsha lint --agents` asks Woodpecker for its agents, and fails on a workflow that no agent can take.
It names the labels no agent offers, and the agents that come closest, with what each lacks.
It needs `WOODPECKER_SERVER` and an admin's `WOODPECKER_TOKEN`, the variables `woodpecker-cli` reads.

`naqsha queue` reads Woodpecker's queue (`/api/queue/info`) and its agents.
It prints each task waiting there that no agent can take, and each that has waited longer than `--older <seconds>` (`NAQSHA_QUEUE_SECONDS`, default 3600), with its pipeline, its pull request and its labels.
It exits 1 when it prints one, so a scheduler or a status line can show it:

```text
$ naqsha queue
acme/app pipeline 5 (pull request #5252), task lint (labels: machine=mac, repo=acme/app): no agent can take it (closest: mac-1, which lacks machine=mac (its own labels: lane=mac)); it has waited 8d 0h, longer than 1h 0m
acme/app pipeline 5: pull request #5252 is closed, so cancel it: woodpecker-cli pipeline stop acme/app 5 (or naqsha queue --fix)
naqsha queue: 1 tasks stuck in the queue
```

A pipeline with a task no agent can take, whose pull request on GitHub is closed, can't be of use: `queue` says how to cancel it, and `queue --fix` cancels it.
A cancelled pipeline's tasks no longer count, so `--fix` exits 0 when they were all it found.
It asks GitHub with `GITHUB_TOKEN` when it is set (a private repo needs one).

## The map as a picture

The map comes in three forms, each for its own reader:

| Form | For |
| --- | --- |
| `naqsha explain --mermaid` | A person who wants to see at a glance what starts the CI, and what waits for what |
| `naqsha explain` | A person who wants the detail: each need, its reason and what the work costs |
| `naqsha explain --json` | A program or an agent |

`--mermaid` prints a [Mermaid](https://mermaid.js.org) flowchart, as text.
GitHub draws it in a Markdown file, an issue or a pull request when it is in a code block marked `mermaid`.
This is the picture of this repo's own CI:

```mermaid
flowchart LR
  start(["manual<br/>pull_request<br/>push"])
  needs[/"<b>needs</b><br/>configs: 1<br/>files: 6"/]
  subgraph flow["test"]
    s0{{"ready"}}
    s1["shellcheck"]
    s2["tests"]
    s3["tests-release"]
    s4["tests-bash-3.2"]
    s5["tests-jq-1.7.1"]
  end
  start --> s0
  s0 --> s1
  s0 --> s2
  s0 --> s3
  s0 --> s4
  s0 --> s5
  needs -.-> s0
  stop(["stops here"])
  s0 -. "a need is missing" .-> stop
```

With one workflow in the folder, the picture is of its steps, as here:
- What starts the workflow, and the needs `ready` checks, counted by [setting](#settings).
- The steps, in the order Woodpecker starts them: one after the other, or, [with `depends_on`](#steps-with-depends_on), each after the steps it names, so steps that run side by side are drawn side by side.
- Where the workflow stops when a need is missing.

With more than one, the picture is of the workflows, grouped by the events that start them, with an arrow to each from the workflows it waits for.
`naqsha explain --mermaid --workflow <name>` then draws one workflow's steps.

The picture of a large repo stays readable:
- A workflow with more than 8 links one way says how many in its box ("32 workflows wait for it"), and those links aren't drawn.
- The workflows of a group with no link to draw share one box.

A dashed box is a name in a `depends_on` that isn't in the folder, or in the workflow.
The picture doesn't say branches, paths, reasons or costs; the other two forms do.

In `explain --json`, each workflow has `depends_on`, the workflows it waits for, and `step_links`, a list of `{step, after}`: the steps each step waits for, `[]` for one that starts at once.

## Commands

| Command | What it does |
| --- | --- |
| `naqsha` | The plugin, as Woodpecker runs it: checks the needs in the checkout (`CI_WORKSPACE`), and exits 1 when one is missing, 2 for settings it can't read |
| `naqsha explain [<dir>] [--base <url>] [--checks \| --costs] [--json]` | The map: every workflow in `<dir>` (default `.woodpecker`), what it does, when it runs, its steps and their needs with each one's reason, each config and file as a link under `<url>`, else the `origin` remote's GitHub page, else a path, and under each line that says a cost, [its note](#what-explain-says-of-each-cost); with `--json`, as one JSON object, for a program or an agent. A file it can't read is named (under `unreadable` with `--json`), the rest are mapped, and it exits 2. With `--checks`, only the table of [every check](#what-a-workflow-checks) and where it runs. With `--costs`, only [the map by kind of cost](#what-explain-says-of-each-cost), a part per kind |
| `naqsha explain [<dir>] --mermaid [--workflow <name>]` | [The map as a picture](#the-map-as-a-picture), a Mermaid flowchart: the workflows, or with `--workflow` (or when there is only one) that workflow's steps. Exits 2 for a workflow that isn't there |
| `naqsha lint [<dir>] [--strict] [--agents]` | Fails on a workflow whose first step isn't `ready` (one with no clone too), a [clone step](#a-workflow-that-clones-with-its-own-program) that isn't first, is no plugin step, or is in a workflow without `skip_clone: true`, a need in a workflow with no clone that reads the checkout, a `ready` step with commands, settings the schema (with the extension's kinds) doesn't allow, a step that doesn't wait for `ready` in a workflow with `depends_on`, a `ready` step without `does`, a need with no reason under `why` or a reason with no need, a secret a later step gets (`from_secret`) that the `ready` step's `secrets` don't list, a `ready` step without `leaves`, a thing left that no workflow cleans on a cron or itself, a thing cleaned that none leaves, a thing cleaned or left that a workflow `keeps`, a [`reaches`](#where-the-steps-reach) token that `secrets` doesn't list, a `<file>#<NAME>` place whose file isn't in the checkout or has no `NAME=` line, a place's [`pin`](#a-repo-the-steps-read-at-a-pin) that isn't in the checkout, a `trigger: ci-changes` workflow whose `when` isn't the CI process's paths, a `trigger: own-changes` one whose `when` isn't the paths its own needs name, a program's `from` that names no program on the list, a `pin` that isn't in the checkout, a program from an image or cache whose `holds` doesn't list it, a name [taken](#files-and-caches-a-workflow-makes) or a program's cache that no workflow makes, a file or cache made by more than one workflow, a file's `step` that isn't there, a cache made that no workflow cleans, a [service container](#service-containers) that `services` doesn't list, a [service's secret](#a-service-named-by-its-secret) that `secrets` doesn't list, a bare service name that is no container where there's no extension, a [`step:<name>` builder](#which-tool-builds-it) that is no plugin step after ready or builds another `dockerfile`, an [`only`](#running-only-when-a-condition-holds) with no extension, and a short name an extension doesn't [declare](#the-names-it-knows) (an extension that doesn't say its names is noted once); warns on a hand-written `path.include` in a workflow with no `trigger`, a [program](#programs-the-steps-run) with no `pin`, an image reference with no fixed tag or digest (a service container's image too), on a [check that repeats](#what-a-workflow-checks) another before a merge, on a place's `pin` that doesn't name its repo, on a [`stage` that doesn't match the `when`'s events](#stages-and-events), on a check's [`paths` or `label` its step's `when` doesn't say](#when-a-check-runs), on a check's [program whose source the map doesn't say](#where-a-checks-programs-come-from), and on a [practice](#practices-the-same-work-for-less) a workflow breaks with no exception; it fails on an exception with no reason, or one that names no practice; with `--strict`, a warning fails it too; with `--agents`, it fails on a workflow [no agent can take](#tasks-no-agent-can-take) too |
| `naqsha paths [<dir>] [<workflow>] [--write]` | Prints the paths the CI process depends on, as globs, or with a workflow, the paths its own needs name; with `--write`, sets them as each `trigger: ci-changes` (or `own-changes`) workflow's `path.include` on push and pull request |
| `naqsha touches [<dir>] [<path>...]` | Exits 0 when one of the changed paths (else `CI_PIPELINE_FILES`) is the CI process's, naming it, else 1 |
| `naqsha ran <file> [--step <name>] [--settings <file>] [--workflow <name> [<dir>]]` | [Compares the checks with what ran](#comparing-the-checks-with-what-ran): `<file>` is the steps' report, a line for each check. Exits 1, naming each, on a check that ran and isn't on the map, and on one on the map that neither ran nor was said to be skipped; 2 for a report or a settings file it can't read |
| `naqsha practices [<dir> \| <map.json>]... [--ran <report>]... [--json]` | Holds each [practice](#practices-the-same-work-for-less) against the maps (each folder's, default `.woodpecker`, or a file `explain --json` wrote) and the `ran` reports given: the workflows that keep it, each break with both sides and the setting to change, each one an exception excuses, and what can't be judged; with `--json`, as data. Exits 1 on a break no exception excuses, 2 for a map or report it can't read |
| `naqsha queue [--older <seconds>] [--fix]` | Prints each task in Woodpecker's queue [no agent can take](#tasks-no-agent-can-take), and each that has waited longer than `<seconds>` (default 3600), with its pipeline, pull request and labels, and how to cancel a pipeline of a closed pull request (`--fix` cancels it); exits 1 when one is left, 2 when Woodpecker doesn't answer |
| `naqsha schema [<extension>]` | Prints the schema, with the extension's kinds added |
| `naqsha version` | Prints the release's version (`dev` in the repo) |
| `naqsha agents` | Prints what to tell the coding agents that work on a repo's CI, for its `AGENTS.md` or `CLAUDE.md` |

The plugin needs `bash`, `jq`, `git` and `curl`; `explain` and `lint` read the files with [yq](https://github.com/mikefarah/yq), and `lint` checks them with [jsonschema](https://github.com/sourcemeta/jsonschema).
`ran` needs only `bash` and `jq`, and `yq` with `--workflow`.
The oldest `jq` Naqsha works with is 1.7.1, the one Ubuntu 24.04 has.

## Agents read the map first

The map is the one place a repo's CI says what it needs, so an agent that changes CI starts there.
`naqsha agents >> AGENTS.md` (or `CLAUDE.md`) tells it to:
- read the map (`naqsha explain --json`)
- change the `ready` step's settings before the steps that use them, each need with its reason
- run `naqsha lint` before committing
- fix the need a failed `ready` step names, not work around it

`lint` holds the map to the steps: a secret a step gets that `ready` doesn't list fails it, so a change that skips the map doesn't pass.

## Where Woodpecker finds it

Each [release](https://github.com/Novosapiens/naqsha/releases) has the program as one file, `naqsha`, with the schema inside it.
A release made with `--image` also has the plugin's image, `ghcr.io/novosapiens/naqsha:v<version>` (see [Releases](#releases)).

- On Woodpecker's local backend, which runs steps as processes, a plugin step's `image` is the name of a program on the agent's `PATH`, run in the step's workspace: put the release's `naqsha` there (or `bin/naqsha`, with `schema/` beside it, as in this repo).
- On the Docker or Kubernetes backend, `image` is the image, `ghcr.io/novosapiens/naqsha:v<version>`.

The step is the ready step when it is named `ready` and its image's name, without registry, tag or digest, is `naqsha`.

## Tests

`tests/` holds the tests, run with [bats](https://github.com/bats-core/bats-core), [bats-support](https://github.com/bats-core/bats-support) and [bats-assert](https://github.com/bats-core/bats-assert) on `BATS_LIB_PATH`: `bats tests`.
With `NAQSHA_TEST_BASH` set to a bash, the program runs under that bash; `tests/local-ci` runs them so under bash 3.2, the one macOS has.
With `NAQSHA_TEST_JQ` set to a `jq`, the program runs on that `jq`; `tests/local-ci` runs them so on jq 1.7.1.
`tests/local-ci` runs them on `bin/naqsha` and again on a release's one file (`NAQSHA=<file> bats tests`).
`tests/woodpecker.bats` runs Naqsha in Woodpecker itself, with `woodpecker-cli exec` on the local backend. Woodpecker compiles each workflow, hands the `ready` step its settings and secrets as it does in production, and starts no step after a failed one. Without `woodpecker-cli` on `PATH`, these tests are skipped.

This repo has no hosted CI: GitHub Actions doesn't run for it, so a pull request's checks on GitHub are none.
This repo's own CI is a Woodpecker workflow, [`.woodpecker/test.yml`](.woodpecker/test.yml), and it starts with a `ready` step.
`tests/local-ci` runs it on this machine:
1. `naqsha lint` and `woodpecker-cli lint` check `.woodpecker/`.
2. `woodpecker-cli exec` runs the pipeline, with this checkout's `bin/` first on `PATH`, so `image: naqsha` is `bin/naqsha`.
3. The pipeline runs ShellCheck, then the tests under the bash on `PATH`, again on a release's one file, again under bash 3.2 (`tests/bash-3.2`), and again on jq 1.7.1 (`tests/jq-1.7.1`), all side by side.

The first time it runs, `tests/local-ci` fetches or builds its tools, pinned, into `.cache/local-ci`; building `woodpecker-cli` needs Go.
Where `/bin/bash` isn't bash 3, it builds bash 3.2 too, which needs a C compiler, `make` and `bison`.

`tests/ci` runs the same CI on a commit in a pod, a small Linux machine in a Kubernetes cluster, so that no test runs on your machine.
Your clone's git config names the pod:

```bash
git config naqsha.ciPod my-pod
git config naqsha.ciKubeconfig ~/.kube/my-cluster   # else kubectl's own
tests/ci --install                                  # before each git push from this clone
```

`tests/ci` runs it on `HEAD`, and `tests/ci <commit>` on another commit; what isn't committed isn't tested.
With a pod named, nothing falls back to your machine: when the pod can't be reached, or the run doesn't finish, `tests/ci` fails and says so.
With none named, or with `NAQSHA_CI_LOCAL=1`, it runs `tests/local-ci`.
In a Linux pod the tests don't meet macOS's own tools (`sed`, `date`): `NAQSHA_CI_LOCAL=1 tests/ci` on a Mac does.
What the pod needs is at the top of [`tests/ci`](tests/ci).

What the tests found Woodpecker does:
- Once a step has `depends_on`, a step that names none starts at once, even when `ready` fails.
- A top-level list of plain values reaches the plugin joined with commas, so an item with a comma arrives as two.
  A list with a map in it, such as `services: [{secret: NAME}]`, reaches it as JSON, whole.
- A secret Woodpecker doesn't have stops the pipeline before `ready` runs, so `ready`'s secret check is for one that is set but empty, or holds the placeholder.
- Woodpecker substitutes `${...}` in the file itself, without the secrets, so a step that reads a secret in its shell writes `$${NAME}`.

## Releases

`build/release <version> <out>` writes a release's one file: `bin/naqsha` with its version set and the schema after its last line.

A release is made from this machine, with `build/publish <version> [--image] [--dry-run]`, from a clean checkout of `main` as `origin` has it:
1. It writes the release's one file to `dist/naqsha` and runs [`tests/ci`](#tests), in the pod when your clone names one; when a test fails, nothing is published.
2. It tags `v<version>` and pushes the tag.
3. It makes the GitHub release (`gh release create`) with the file, `naqsha`, at a stable URL: `https://github.com/Novosapiens/naqsha/releases/download/v<version>/naqsha`.
4. With `--image`, it builds the plugin's image (`Dockerfile`) for `linux/amd64` and `linux/arm64`, and pushes it as `ghcr.io/novosapiens/naqsha:v<version>` and `:latest`, with this machine's `docker`, logged in to `ghcr.io`.

`--dry-run` stops after the tests and says what it would do. A step already done (the tag, the release) is kept, so a run that stopped can be run again.

## License

[Apache-2.0](LICENSE).
