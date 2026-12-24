# 108. Practices and their exceptions

## Status

Accepted 2026-12-24 · Issue [#108](https://github.com/Novosapiens/naqsha/issues/108)

## Context

Wasted CI work is found today only when someone reads the logs of a slow run.
Much of it is two like things on the map doing the same work two ways, where one way costs more:
a step downloads a tool another workflow's image holds, or one lint gets every file while a lint beside it gets the changed ones.
Since #78 the map says enough to ask that.
Some waste shows only in what ran, such as a slow check that seldom fails but runs on every pull request.
Some is known only to one project's tools, such as a build tool's flags.

Neev runs Naqsha in the CI of each repo it sets up, and keeps their maps.
So a finding can point at a step in the same repo, or in another repo that does the same work for less.

The issue asked for two decisions: the form of a practice, and the form of an exception to one.
It also asked whether a practice's rule is jq in `bin/naqsha`, or data a project can read.

## Decision

**A practice** is a JSON object with five keys:

- `name`: a name that stays the same in every project, in lowercase words joined by dashes (`changed-files-on-a-pull-request`).
- `says`: one sentence, the practice itself.
- `cost`: the kind of cost it is about, one of the kinds in the README's table "What a run's work costs".
- `reads`: the settings and report fields it reads, as a list of paths (`checks.<name>.files`, `ran: seconds`).
- `rule`: a jq program.

The rule is data, and it is jq.
Naqsha's own practices are written in this form in `bin/naqsha`, and an extension prints its own in the same form (`<extension> practices`).
Naqsha runs each rule the same way, so its own and an extension's are held against the map alike.

The rule's input is `{maps, runs, limits}`:

- `maps`: each repo's map, as `naqsha explain --json` prints it, with `repo` its name.
- `runs`: each `ran` line of the reports given, placed on its workflow: `{repo, workflow, check, seconds, cache, result}`.
- `limits`: `{slow_seconds, least_runs}`, what counts as slow, and how many runs a practice needs to judge one.

The rule prints one result for each thing it judges: `{verdict, repo, workflow, step, what}`, with `verdict` one of `keeps`, `breaks` or `unjudged`.
A break also has `like`, the other side (the step that does the same work for less, or `null` when no map has one), and `change`, the setting to change.
An unjudged one has `why`: what the map doesn't say.
Naqsha groups the results by practice and workflow; the rule doesn't.

**An exception** is said on the map, in the `ready` step's settings, like `again`:
`exceptions` maps a practice's name to the reason the workflow breaks it, one plain sentence.
A break with a reason is excused: `practices` names it with its reason, and `lint` doesn't warn of it.
`lint` fails on an exception with no reason, and on one that names no practice.
An exception is for a whole workflow: the practice's name says what it is about, and a workflow that breaks it for one check and keeps it for another can still name the check in its reason.

**Several repos** are compared as several maps (the issue's option A).
`naqsha practices` takes folders and files of `explain --json`, and holds each practice against all of them at once, so a finding can name a step in another repo.
A `ran` report belongs to the map named before it on the command line.

**What ran** is read from the `ran` report.
A `ran` line can carry `seconds=<n>`, `cache=hit` or `cache=miss`, and `result=pass` or `result=fail`, each as a field of its own after the check's name.
Each is optional, so an old report reads as it did.
`result` is beside the two the issue named, as "seldom fails" needs it.

**The first practices** are one for each kind of cost the map can judge alone, and two that need what ran:

| Practice | Kind of cost |
| --- | --- |
| `programs-from-an-image` | Getting programs and images |
| `changed-files-on-a-pull-request` | How much a check covers |
| `passed-files-not-checked-again` | When a check runs |
| `git-lfs-only-with-lfs-files` | Getting the repo |
| `started-once` | Starting things |
| `slow-checks-off-pull-requests` | When a check runs (needs what ran) |
| `caches-that-hit` | Reusing results (needs what ran) |

`passed-files-not-checked-again` judges a check after the merge, against a pull request's check in the same repo.
A repeat before the merge is `lint`'s warning already, so it isn't judged again.

`git-lfs-only-with-lfs-files` judges only an LFS that the map says: a `clone:` block that sets `lfs`, or a clone step's `clone.lfs`.
The git plugin turns LFS on by default in every repo, so a clone that has it only by that default can't be judged.
Holding each map to the default would warn nearly every repo, for a choice it never made.
The map says whether a repo keeps files in Git LFS: `lfs_files`, read from its `.gitattributes` files.

## Alternatives considered

- **Rules as jq functions in `bin/naqsha` only:** an extension couldn't add a practice in the same form, and the form would be two forms.
- **Rules as a small language of their own (a list of conditions):** it would need a parser, and still couldn't say all the first practices. jq is already what the map is read with.
- **An exception on each check or program:** most practices are about a workflow's way of working, and a list of names under one setting is easier to read and to check.
- **Several repos by merging each repo's findings (the issue's option B):** a finding couldn't point at the repo that does the same work for less.
- **Placing a run by its workflow's name in the report:** a report has no such field today, and a check's name is almost always in one workflow of a repo. A line whose check is in several workflows of its map, or none, isn't counted.

## Consequences

- `naqsha practices` prints each practice with the workflows that keep it, break it, are excused, or can't be judged; `--json` carries the same.
- `naqsha lint` warns on each break the map doesn't excuse, so `--strict` fails on it, and fails on an exception with no reason.
- `explain --json` has `repo`, `lfs_files`, and each workflow's `clone_defaults`, so a rule reads all it needs from the map.
- An extension's rule runs with Naqsha's own jq definitions in front of it. They aren't promised to stay the same, so an extension's rule should use only its input.
- A new practice is a rule in `bin/naqsha`, a line in `nq_practices_own`, a section of the README, and tests.
- `docs/ARCHITECTURE.md` has a part on practices.
