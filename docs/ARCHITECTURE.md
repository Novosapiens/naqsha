# Architecture

**Explanation:** how the system is built and why. Goal and phases: [PLAN.md](PLAN.md); the decisions behind it: [adr/](adr/).

> How the system is built **now**. Always accurate.
> When it changes, the same pull request (PR) adds a decision record (an ADR) in `docs/adr/` that says why.

_Last changed by: {{ADR number or PR}}_

## Overview

{{One paragraph and, if useful, a diagram (written in Mermaid, a text format GitHub draws).}}

```mermaid
flowchart LR
  user[User] --> app[App]
  app --> db[(Database)]
```

## Components

| Component | Responsibility | Location | Key ADRs |
|---|---|---|---|
| {{...}} | {{...}} | `src/...` | {{0001}} |

## Data

{{The main things the system stores, where they're stored, who owns them.}}

## Interfaces

{{How this system and others talk to each other: outside APIs, integrations, sign-in.}}

## Cross-cutting

Things that apply to every part of the system.

- **Config and secrets:** {{...}}
- **Errors and logging:** {{...}}
- **Testing approach:** {{how tests are split (unit: one piece alone; integration: pieces together; e2e: the whole system from end to end), where tests live}}
- **Deployment:** {{how it gets to where it runs}}

## Constraints and invariants

{{Limits to work within, and things that must stay true. Changing one needs an ADR.}}
