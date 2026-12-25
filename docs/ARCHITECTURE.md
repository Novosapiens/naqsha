# How Naqsha is built

**Explanation:** this page says how Naqsha is built and why its parts fit as they do.
It is for someone who changes the program.
For what each setting means and how to use a command, read `README.md`, the reference.
For the format itself, read `schema/settings.schema.json`.
The decisions behind the parts are in `docs/adr/`.

## Where the CI map comes from

What a CI step needs is usually scattered: a secret in the workflow file, a tool's version in a script, the right machine in someone's head.
So a missing need is found only when the step fails.
The CI map puts these facts in one place, the `ready` step's settings, and checks them before the steps run.

The map began in Neev, the project Naqsha was split out of.
Neev's issue 5562 and its decision 5562 record where the first list of needs came from.
Neev's repo is private, so this section says what they record.

Three published formats were a guide to what a step can need.
None was adopted whole: the needs stay in Woodpecker's own workflow files, as a plugin step's settings.
The tables match what was taken from each format to the settings that hold it today.

[CWL](https://www.commonwl.org/v1.2/CommandLineTool.html), the Common Workflow Language, describes command-line tools that declare what they need:

| Taken from CWL | Setting today |
| --- | --- |
| The software a tool needs (`SoftwareRequirement`) | `programs` |
| The image it runs in (`DockerRequirement`) | `images` |
| The files it starts with (`InitialWorkDirRequirement`) | `files`, `history` |
| Whether it uses the network (`NetworkAccess`) | None of its own: `services` and `programs` name the sites the steps call and download from |
| The machine's resources (`ResourceRequirement`) | `machine`, which says the system and `awake`, not cores or memory |
| A time limit (`ToolTimeLimit`) | `limits` |
| Whether an earlier result may be used again (`WorkReuse`) | `reuses`, on a check under `checks` |
| Requirements, which a tool must not run without, and hints, which it can | Every need, and `hints` |

[Tekton's tasks](https://tekton.dev/docs/pipelines/tasks/) are the steps of a CI system for Kubernetes:

| Taken from Tekton | Setting today |
| --- | --- |
| Values passed in (params) | None: Woodpecker hands the steps the branch, the commit and the rest |
| Storage that steps share (workspaces) | `takes`, and the caches under `makes` |
| What a task gives back (results) | `leaves`, `keeps` |
| Containers that run beside the steps (sidecars) | `services`; sidecars were only the nearest match |

[SLSA's provenance](https://slsa.dev/spec/v1.1/provenance) is a record of what a build used:

| Taken from SLSA | Setting today |
| --- | --- |
| Values from outside the build (external parameters) | None, as for Tekton's params |
| Values the build system sets itself (internal parameters) | `settings`, `configs`, `options` |
| What the build fetched (resolved dependencies) | `programs` with its `pin`, `history`, and the `pin` under `reaches` |
| What else the build wrote (byproducts) | `leaves`, `keeps` |

Some kinds of need have no source in those formats:

- `secrets` follows Woodpecker's own `from_secret`.
- `reaches`, the access each token needs, and `alone`, what only one step may use at a time, are marked in Neev's record as its own.
- `uses`, `once` and `cleans` were added later, and no record names a source for them.

The settings that aren't needs have no recorded source either, apart from the parts of `makes` and `checks` named above.
They say what the steps do and why: `does`, `why`, `rules`, `runs`, `moves`, `stage` and the others.
Two more parts are Naqsha's own: the `ready` step that checks the needs before each workflow's steps, and the extension that adds a project's own kinds.

These were looked at and not used:

- [Semaphore's preflight checks](https://docs.semaphore.io/using-semaphore/org-preflight): they run once before a whole pipeline, so one bad check can stop everything.
  A `ready` step stops only its own workflow.
  Woodpecker has no such check of its own.
- [Woodpecker's configuration extension](https://woodpecker-ci.org/docs/usage/extensions/configuration-extension), a service that rewrites pipelines: it is one more service to keep running, and the repo's files would no longer show the real steps.
- [Woodpecker's secret extension](https://woodpecker-ci.org/docs/usage/extensions/secret-extension), a service that hands Woodpecker the secrets: checking each secret in `ready` covered the fault seen, with no service to run.

## One program, one format

Naqsha is one bash file, `bin/naqsha`.
It is the plugin that Woodpecker runs as a workflow's `ready` step, and it is the command line too.
The last lines of the file pick what to run from the first word:
no word runs the plugin (`nq_plugin`), and `explain`, `lint`, `paths`, `touches`, `ran`, `practices`, `queue`, `schema`, `version` and `agents` each run their own function.
The comment at the top of the file is the usage text; `nq_usage` prints it.

The format of the `ready` step's settings has one statement: `schema/settings.schema.json`.
The plugin reads its settings by that schema, and `lint` checks the workflow files against it.
So a new setting is a change to the schema first, and the code reads it from there.

Each function's name starts with `nq_`, and each shared value's name with `NQ_`.
A comment above each function says what it takes and what it gives back.
The program needs only `bash`, `jq`, `git` and `curl`, and it must run under macOS's bash 3.2 and on jq 1.7.1.
`explain` and `lint` also need `yq`, to read the YAML files, and `lint` needs `jsonschema`, to check them against the schema.

## Most of the work is jq

The program keeps its data as JSON and does most of its work in jq programs held in shell variables.
Bash calls them, reads their lines, and does what only a shell can: read files, run programs, ask the network.

`NQ_JQ` holds the jq definitions every command shares.
Among them are `nq_steps` (a workflow's steps, as a list), `nq_is_ready` (whether a step is the `ready` step), `nq_parts` (a `ready` step's needs and its hints), `nq_checks` (the checks a workflow says it runs) and `nq_ext` (the needs that are the extension's).
The plugin and the map read the settings through the same definitions, so they can't disagree about them.

Other commands add their own jq to it:
`NQ_EXPLAIN_JQ` and `NQ_EXPLAIN_JSON_JQ` for `explain`, `NQ_MERMAID_JQ` for `explain --mermaid`, `NQ_CHECKS_JSON_JQ` and `NQ_CHECKS_JQ` for `explain --checks`, `NQ_RAN_JQ` for `ran`, `NQ_PRACTICE_JQ` and the rules for `practices`, and `NQ_SETTINGS_JQ` for the `settings` need.

The commands that read the workflow files do it through `nq_read`.
It turns each file in `.woodpecker/` into JSON with `yq`, as one list of `{file, doc}`.
Woodpecker reads a YAML merge (`<<:`) inside a list, which `yq` refuses, so `NQ_MERGE_YQ` and `NQ_MERGE_JQ` write those out first.

## The plugin: the `ready` step

Woodpecker runs a plugin with no arguments and hands it its settings as `PLUGIN_<NAME>` variables.
`nq_plugin` turns them back into one JSON object:
`nq_schema` gives the schema, with the extension's kinds added, and `nq_from_env` reads each variable by the type the schema gives it.
A variable the schema doesn't name stops the step, so a misspelt setting can't pass unseen.

`nq_check` then checks every need, in this order:

1. `nq_only`: the condition that the `only` setting names.
   When it doesn't hold, nothing else is checked, and the steps pass without their work.
2. `nq_secrets_check`: each secret is set, and isn't the placeholder.
3. `nq_reaches`: each repo on GitHub a token must reach, asked of GitHub's API.
4. `nq_settings`, `nq_limits`, `nq_builders` and `nq_checks_hand`: what the steps after `ready` get in the settings file (below).
5. For the needs and then the hints (`nq_parts`): `nq_part_check` checks the kinds this program knows itself, `nq_secret_services` checks a service whose address is in a secret, and `nq_part_sources` asks the extension about a source only it knows.
6. `nq_ext_check`: every other kind goes to the extension.

A need that isn't there goes through `nq_missing`.
It prints what is missing and how to fix it, and adds the need to `NQ_MISSING`.
While a hint is being checked, `NQ_HINT` is true, and `nq_missing` only notes it.
At the end, `nq_check` names every missing need and returns 1, so Woodpecker starts no step after `ready`.
It returns 2 for settings it can't read, or an extension that can't run.

## The settings file

The `ready` step is the one step that has read the settings.
So it hands the steps after it what they need from them, in one JSON file in the workspace: the settings file.
Its path is the `settings` need's `to`, else `.naqsha/settings.json`.

- `nq_settings` writes the values of the config file's keys, or the schema's defaults, each by its key.
  It writes first, and makes the file new.
- `nq_limits` adds `limits`, each time in seconds.
- `nq_builders` adds `builders`: for each image the workflow makes, the first tool on its list that works here.
  `nq_builder_works` asks whether one does.
- `nq_checks_hand` adds `checks` and `stage`, as the map says them.
  `nq_checks_lists` gives each check its `list`, the files it gets this run.
- `nq_skip_write` adds `skip`, when the workflow has an `only` condition.

Each one after `nq_settings` keeps the keys already in the file.
Nothing of the checks is checked when the plugin runs; `ran` compares them with what ran.

## `ran`: what the steps say they ran

`nq_ran` reads the steps' report: a line per check, saying it ran, or it was skipped and why.
It compares the report with the map's checks.
By default those are the ones `ready` handed over, in the settings file (`nq_ran_settings`), so it needs no `yq`.
With `--workflow`, they are the ones a workflow's file says (`nq_ran_workflow`).
`NQ_RAN_JQ` does the comparing, and `nq_ran_say` prints it.
A check that ran and isn't on the map, and one on the map that neither ran nor was said to be skipped, fail it.

A `ran` line can say more after the check's name: `seconds=<n>`, `cache=hit` or `cache=miss`, and `result=pass` or `result=fail`.
`NQ_RAN_LINE_JQ` reads those fields (`nq_ran_extra`), and the rest of the line is what the check ran on.
`ran` prints them beside the check; `practices` judges with them.

## `practices`: the same work for less

A practice is a way to do a run's work for less, such as a lint that gets the changed files on a pull request.
Its form is in `docs/adr/108-practices-and-their-exceptions.md`: a name, one sentence, a kind of cost, what it reads, and a rule.
The rule is a jq program, so Naqsha's own practices and an extension's are run the same way.

`nq_practices` reads its maps first.
`nq_practices_map` gives one repo's map: a folder's, from `nq_explain --json`, or a file that holds one.
Each `--ran` report is read with `nq_ran_extra`, and belongs to the map named before it.

`nq_practices_run` does the rest:

1. `NQ_PRACTICE_INPUT_JQ` makes the rules' input, `{maps, runs, limits}`, and places each run on the one workflow whose `ready` step has its check.
2. `nq_practices_list` gives every practice: `nq_practices_own`, this program's, then each extension's (`nq_practices_ext`, the word `practices`).
   A name already on the list keeps its first.
3. `nq_practices_judge` runs each rule, with `NQ_JQ` and `NQ_PRACTICE_JQ` in front of it, and keeps the results in their form.
   A rule that can't run is named, and its practice has no results.
4. `NQ_PRACTICES_JQ` groups the results by practice and workflow, and holds each break to the workflow's `exceptions`: one with a reason is excused.

`NQ_PRACTICES_TEXT_JQ` prints the findings in words; `--json` prints them as they are.
`nq_lint_practices` runs the same on one folder's map, with no report: it warns on each break that isn't excused, and fails on an exception with no reason or a name that is no practice.

The rules read only the map.
So `explain --json` says what they need that the settings don't: the repo's name (`nq_repo`), whether it keeps files in Git LFS (`nq_lfs_files`), and which keys of a workflow's clone are the git plugin's defaults (`nq_clone_defaults`).

## `explain` and `lint`: the map

`nq_explain` prints the map: every workflow, its steps, and the needs of each, with their reasons.
It reads the files with `nq_read`, and `nq_base` gives the links' start, the origin remote's GitHub page.
The extension explains its own kinds (`<extension> explain`), and its lines are put in their place.
With `--json` it prints the map as one object, for a program or an agent.
With `--mermaid` it draws the map for people (`nq_explain_mermaid`): `NQ_MERMAID_JQ` reads only the `--json` object, so the picture and the data can't differ.
With `--checks` it prints only the checks, by tool, with where each one's program comes from (`nq_check_programs`, `nq_check_files`).

`nq_lint` checks the same files and changes nothing.
It checks that each workflow starts with a `ready` step, or a clone step and then `ready`, and that each step after `ready` waits for it.
It checks the settings against the schema, with `jsonschema`.
It checks that each need has a reason under `why`, and each reason a need.
It also checks that each secret a later step gets is in `ready`'s secrets, and that a short name an extension uses is one it declares.
A problem exits 1; with `--strict`, a warning does too.
With `--agents`, it also checks that an agent Woodpecker has can take each workflow's labels (below).

`nq_agents` prints what to tell the coding agents that change a repo's CI: read the map first.

## `queue` and `lint --agents`: tasks no agent can take

Woodpecker gives a task to an agent whose labels match the task's, and a task no agent matches waits for ever.
`NQ_AGENT_JQ` holds that match, so `lint --agents` and `queue` decide it the same way:
`nq_offers` is what an agent offers, `nq_lacks` what it lacks of a task's labels, `nq_agents_for` the agents that lack nothing, and `nq_closest` the ones that lack the least.
`nq_wp` is the one caller of Woodpecker's API, with `WOODPECKER_SERVER` and `WOODPECKER_TOKEN`, and `nq_wp_agents` reads the agents that take tasks.
`nq_lint_agents` matches each workflow's labels for `lint --agents`.
`nq_queue` reads the queue, each task's pipeline and repo, and prints each task no agent can take or that has waited past `--older`.
`nq_pr_state` asks GitHub whether a pipeline's pull request is closed; such a pipeline is one to cancel, and `--fix` cancels it.
These are the only commands that talk to Woodpecker: the rest read the files alone.

## `paths` and `touches`: what the CI depends on

`nq_paths_json` lists the paths the CI depends on, as globs.
These are the `.woodpecker/` folder, each file a need names, the extension's command, and the paths the extension names (`<extension> paths`).
`nq_glob` writes each one as a glob for Woodpecker.
`nq_paths` prints them; with `--write`, it sets them as `path.include` of each workflow whose `trigger` asks for it, and `nq_expected` says what each one must have.
`nq_touches` says whether a change touches one of those paths.
`lint` uses the same lists, so a workflow's `path.include` can't fall behind its needs.

## Extensions and kinds

Naqsha checks some kinds of need itself: `configs`, `files`, `history`, `machine`, `secrets`, `settings`, `limits`, services and programs given as a URL, images given with a registry, and `reaches` on GitHub.
Every other kind is an extension's.
An extension is a command the `extension` setting names, and `nq_ext_run` runs it from the checkout's root, with a word after it.

- `schema`: its kinds, as JSON Schema properties.
  `nq_schema` adds them to Naqsha's schema, at the top and under `hints`.
  A kind Naqsha's schema has itself keeps Naqsha's definition.
  So the plugin and `lint` read an extension's kinds just as they read Naqsha's.
- `check` and `explain`: they read the extension's needs (`nq_ext`) on stdin.
  `nq_secrets_env` puts each secret in its environment, inside a subshell, so the secrets stay there.
- `names`, `paths`, `builder`, `source` and `only`: each is optional.
  `nq_names_load` asks for the names once and keeps them in `NQ_NAMES`.
  An extension that doesn't know a word is treated as one that has nothing to say.

`naqsha schema <extension>` prints the schema with the extension's kinds added.

## A release

A release is one file, so it can be fetched and run alone.
`build/release` writes it: `bin/naqsha` with its `NAQSHA_VERSION=dev` line set to the version, then the line `__NAQSHA_SCHEMA__`, then the schema.
`nq_own_schema` reads the schema back: from after that line in a release, else from `schema/` in the repo.
The program's last line is `exit`, so the schema after it never runs.

`build/publish` makes a release from a clean checkout of `main`.
It writes the file to `dist/naqsha` with `build/release` and runs `tests/ci`.
Then it tags the version and makes the GitHub release with the file.
With `--image`, it builds the plugin's image from the `Dockerfile` (Alpine, with `bash`, `jq`, `git`, `curl` and `dist/naqsha`) for two platforms, and pushes it.
GitHub Actions doesn't run for this repo, so this runs on a person's machine.

## Tests

The tests are bats tests in `tests/`.
`tests/naqsha.bats` plays Woodpecker: it hands the program its settings as Woodpecker does, in a checkout of its own.
`tests/fake-curl` stands in for the network.
`tests/woodpecker.bats` runs Naqsha in Woodpecker itself.
`tests/local-ci` runs this repo's own Woodpecker workflow, `.woodpecker/test.yml`, which runs the tests on `bin/naqsha`, on a release's one file, under bash 3.2 and on jq 1.7.1, side by side.
`tests/ci` runs `tests/local-ci` on a commit in a pod: it sends the commit's files with `git archive` and `kubectl exec`, and reads how the run ended from its last line, so a run that was cut short never counts as passed.
The clone's git config names the pod, as this repo is public and the pod isn't.
