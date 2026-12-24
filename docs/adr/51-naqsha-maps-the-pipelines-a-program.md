# 51. Naqsha maps the pipelines a program writes, not the program

## Status

Accepted 2026-12-24 · Issue [#51](https://github.com/Novosapiens/naqsha/issues/51)

## Context

Naqsha reads the YAML files in `.woodpecker/`.
Some projects have no YAML: a program writes the pipelines when each one starts.
[opencloud-eu/opencloud](https://github.com/opencloud-eu/opencloud)'s CI is 4,124 lines of Starlark in `.woodpecker.star`.
Woodpecker can't run Starlark itself, so a configuration service runs it and hands Woodpecker the pipelines.
What it writes depends on the event, the pull request's title, the cron's name and whether the repo is public.

The issue asked for one of three choices:
the program writes the `ready` steps; Naqsha reads a folder of the pipelines the program writes; or not now, and the README says Naqsha maps YAML only.

## Decision

The first two together, as they already work and need no change to `bin/naqsha`:

- The program puts a `ready` step first in each pipeline it writes. The plugin checks it when the pipeline runs.
- A project saves what the program writes into a folder, a file for each case it cares about, and runs `naqsha lint <folder>` and `naqsha explain <folder>`. Both already take any folder.

The README's section "CI a program writes" says this, with an example that a test lints and explains from a folder that isn't `.woodpecker/`.

## Alternatives considered

- **Not now, YAML only:** it would tell such projects Naqsha is not for them, when both ways already work.
- **Naqsha runs the program (a Starlark interpreter, or a call to the configuration service):** it would add a dependency beyond `bash`, `jq`, `git`, `curl`, `yq` and `jsonschema`, and it would still need every input Woodpecker hands the program, for each case. The project knows which cases matter; Naqsha doesn't.
- **A new setting or command for generated CI:** nothing needs one; `lint` and `explain` take a folder.

## Consequences

- A project with generated CI gets the plugin's checks with no change to Naqsha.
- Its map is of the cases in its folder, and of no others. A folder that is out of date maps old pipelines: keeping it the program's output is the project's work.
- If projects ask for Naqsha to write the folder itself, that is a new proposal.
