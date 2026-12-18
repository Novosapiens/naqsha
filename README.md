# Naqsha: CI Map

Naqsha (نقشہ, नक़्शा: "map") is a [Woodpecker CI](https://woodpecker-ci.org) plugin.
It checks what each workflow's steps need before they run, and prints the map of your CI.

This README is the reference: what a ready step's settings may say, what the plugin checks, and the commands that print and check the map.

Each workflow in `.woodpecker/` says what its steps need before they run: config files, secrets, services, the clone's history, the machine.
Its first step, `ready`, is a Woodpecker plugin step: `image` is this plugin, and its `settings` are the needs.
When one is missing, the step fails and names each one, and Woodpecker starts no step after it.
So a missing key or an unset service is found in seconds, with its fix, not at the end of a long step.

The one statement of the format is [`schema/settings.schema.json`](schema/settings.schema.json).

## A ready step

```yaml
steps:
  - name: ready
    image: naqsha
    settings:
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
  - name: test
    image: bash
    environment: *secrets
    commands: [make test]
```

A plugin step has no `commands` or `environment`.
Each secret the steps after `ready` get goes under `secrets`, under the variable name they get it as; a YAML anchor shares it with them.

## Settings

| Setting | What it says | What the plugin checks |
| --- | --- | --- |
| `configs` | Each tool's own config file, which holds its project-wide options: a path, or a list of them | The file is in the checkout |
| `options` | The options a step passes a tool for its run alone | Nothing: said on the map |
| `files` | Other files the steps read | Each is in the checkout |
| `history` | `full`: the steps read the repo's whole history | The clone isn't shallow |
| `machine` | `darwin` or `linux`, and `awake` | The machine's system; `awake`: `caffeinate` or `systemd-inhibit` is there |
| `services` | A URL the steps call, or a name the extension knows | A URL answers (any HTTP status but 5xx) |
| `images` | An image the steps start: a reference with a registry, tag or digest, or a name the extension knows | A reference can be pulled, asked with `crane`, `skopeo` or `docker`; with none, a note |
| `uses` | How much of each place with a limit the steps take: a number, or `<least>-<most>` | Nothing: said on the map, for a tool that counts the places |
| `leaves`, `alone` | What the steps leave behind; what only one step may use at a time | Nothing: said on the map |
| `secrets` | The secrets the steps get, under their variable names | Each is set, and isn't the `placeholder` |
| `placeholder` | A value a secret holds while it isn't really set | |
| `hints` | Needs the steps do without, of the kinds above | A missing one is only noted |
| `extension` | A command that checks the kinds the schema doesn't know | See below |

Woodpecker hands each setting to the plugin as a variable, `PLUGIN_<NAME>`: a list of plain values joined with commas, a map as JSON.
The plugin reads them back by the schema, and refuses a setting it doesn't know.

## An extension

An extension adds kinds of need of its own.
It is a command, named in the `extension` setting and run from the checkout's root, with one word after it:

| Word | What it does |
| --- | --- |
| `schema` | Prints a JSON object whose `properties` are its kinds; they join the schema's kinds, at the top and under `hints` |
| `check` | Reads `{"needs": {...}, "hints": {...}}` on stdin (its kinds, and the services and images given by a bare name), with each secret in its environment under its name; prints a line each, and exits 1 when one is missing, 2 for one it can't read |
| `explain` | Reads the same, and prints a line each for the map |

## Commands

| Command | What it does |
| --- | --- |
| `naqsha` | The plugin, as Woodpecker runs it: checks the needs in the checkout (`CI_WORKSPACE`), and exits 1 when one is missing, 2 for settings it can't read |
| `naqsha explain [<dir>] [--base <url>] [--json]` | The map: every workflow in `<dir>` (default `.woodpecker`), its steps and their needs, each config and file as a link under `<url>`, else the `origin` remote's GitHub page, else a path; with `--json`, as one JSON object, for a program or an agent |
| `naqsha lint [<dir>]` | Fails on a workflow with a clone whose first step isn't `ready`, a `ready` step with commands, settings the schema (with the extension's kinds) doesn't allow, and a secret a later step gets (`from_secret`) that the `ready` step's `secrets` don't list |
| `naqsha schema [<extension>]` | Prints the schema, with the extension's kinds added |
| `naqsha agents` | Prints what to tell the coding agents that work on a repo's CI, for its `AGENTS.md` or `CLAUDE.md` |

## Agents read the map first

The map is the one place a repo's CI says what it needs, so an agent that changes CI starts there.
`naqsha agents >> AGENTS.md` (or `CLAUDE.md`) tells it to:
- read the map (`naqsha explain --json`)
- change the `ready` step's settings before the steps that use them
- run `naqsha lint` before committing
- fix the need a failed `ready` step names, not work around it

`lint` holds the map to the steps: a secret a step gets that `ready` doesn't list fails it, so a change that skips the map doesn't pass.

The plugin needs `bash`, `jq`, `git` and `curl`; `explain` and `lint` read the files with [yq](https://github.com/mikefarah/yq), and `lint` checks them with [jsonschema](https://github.com/sourcemeta/jsonschema).

## Where Woodpecker finds it

On Woodpecker's local backend, which runs steps as processes, a plugin step's `image` is the name of a program on the agent's `PATH`, run in the step's workspace: put `bin/naqsha` (with `schema/` beside it, as in this repo) on the agents' `PATH`.
A container image for the Docker and Kubernetes backends is to come.

## Tests

`tests/` holds the tests, run with [bats](https://github.com/bats-core/bats-core), [bats-support](https://github.com/bats-core/bats-support) and [bats-assert](https://github.com/bats-core/bats-assert) on `BATS_LIB_PATH`: `bats tests`.

## License

[Apache-2.0](LICENSE).
