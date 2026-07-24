# Managing projects

A **managed project** is a repo this platform's agents operate on. Each one is a
directory under `clusters/ops/projects/` — declared in git, onboarded by PR, and
recoverable from this repo alone (no console/DB state).

## Layout

    clusters/ops/projects/<project>/
      project.yaml     # platform wiring: project slug, repo, tokenSecret, optional taskQueue/externalSecretRefs
      agentops.json    # the project's config, native format (omit to read it from the target repo instead)
    secrets/projects/<project>/
      github-token.enc.yaml   # SOPS-encrypted; K8s Secret named by project.yaml's tokenSecret

## project.yaml fields

| Field | Required | Meaning |
|-------|----------|---------|
| `project` | yes | Short unique slug. |
| `repo` | yes | `owner/repo` this project maps to. |
| `tokenSecret` | yes | Name of the K8s Secret holding the project's GitHub token. May be shared across projects. |
| `taskQueue` | no | Worker task queue; mirrors `agentops.json` `.worker.taskQueue`. |
| `externalSecretRefs` | no | Extra secrets the worker mounts; mirrors `agentops.json` `.worker.externalSecrets`. |

## agentops.json

Byte-for-byte the config a repo would carry in its own `.agentops/agentops.json`. Keeping it
here lets you onboard/operate a repo **without committing anything to it**. Omit the file to
have the engine read `agentops.json` from the target repo instead.

## Onboarding

Use the `add-project` skill (`.claude/skills/add-project`), or by hand: copy
`clusters/ops/projects/example/`, edit `project.yaml`, drop in `agentops.json`, create the
SOPS token secret, run `./scripts/validate-manifests.sh`, and open a PR.

## Why git, not a database

Onboarding is a reviewable PR; a wiped Postgres does not lose the registry; and there is no
runtime service in the resolution path. See `docs/superpowers/specs/2026-07-24-projects-as-gitops-design.md`.
