# Managing projects

A **managed project** is a repo this platform's agents operate on. Each one is a
directory under `clusters/ops/projects/` — declared in git, onboarded by PR, and
recoverable from this repo alone (no console/DB state).

## Layout

    clusters/ops/projects/<project>/
      project.yaml     # required: platform wiring — project slug, repo, tokenSecret
      agentops.json    # optional: the project's config, native format (omit to read it from the target repo instead)
      worker.yaml      # optional: marks the project Tier-2 — image, optional taskQueue/replicas/externalSecretRefs
    secrets/projects/<project>/
      github-token.enc.yaml   # SOPS-encrypted; K8s Secret named by project.yaml's tokenSecret

`clusters/ops/projects/example/` is a placeholder with all three files — copy it to
onboard a real project, or delete it if you don't want a sample lying around.

## project.yaml fields

| Field | Required | Meaning |
|-------|----------|---------|
| `project` | yes | Short unique slug. |
| `repo` | yes | `owner/repo` this project maps to. |
| `tokenSecret` | yes | Name of the K8s Secret holding the project's GitHub token. May be shared across projects. |

## agentops.json

Byte-for-byte the config a repo would carry in its own `.agentops/agentops.json`. Keeping it
here lets you onboard/operate a repo **without committing anything to it**. Omit the file to
have the engine read `agentops.json` from the target repo instead.

## worker.yaml (Tier-2, optional)

Present only for projects that get their own dedicated worker Deployment. The
`project-workers` ApplicationSet is a **git-files generator** over
`clusters/ops/projects/*/worker.yaml` — one `project-worker-<slug>` Application per
file it finds. A project directory with no `worker.yaml` simply doesn't match the
glob and gets no Tier-2 worker.

| Field | Required | Meaning |
|-------|----------|---------|
| `image` | yes | Worker container image. |
| `taskQueue` | no | Temporal task queue; defaults to `proj-<slug>`. |
| `replicas` | no | Defaults to `1`. |
| `externalSecretRefs` | no | Extra K8s Secret names the worker mounts (`envFrom`). |

These mirror the `worker` block in the project's `agentops.json`, if it has one.

## The `managed-projects` ConfigMap

`clusters/ops/projects/kustomization.yaml`'s `configMapGenerator` packs each
project's `project.yaml` and `agentops.json` (never `worker.yaml` — the engine
doesn't need it, only the ApplicationSet reads it) into one `managed-projects`
ConfigMap in `dev-agents`, keyed `<slug>__project.yaml` / `<slug>__agentops.json`
(double underscore). The `managed-projects` Application (`clusters/ops/managed-projects/`)
renders it; the engine worker + gateway mount it read-only at `/etc/managed-projects`.

Kustomize's `configMapGenerator` can't glob a directory, so **onboarding a project
means appending its file(s) to that `kustomization.yaml` in addition to creating its
directory** — the `add-project` skill does this for you, and
`./scripts/validate-manifests.sh` fails if a project's files exist but aren't listed
there (configMap-coverage check).

## Onboarding

Use the `add-project` skill (`.claude/skills/add-project`), or by hand: copy
`clusters/ops/projects/example/`, edit `project.yaml`, drop in `agentops.json`
and/or `worker.yaml` (delete whichever you don't need), append the new project's
keys to `clusters/ops/projects/kustomization.yaml`, create the SOPS token secret,
run `./scripts/validate-manifests.sh`, and open a PR.

## The shared `github-token` secret

The engine resolves each project's token from the K8s Secret named by its
`tokenSecret` field — commonly the shared `github-token` Secret (key
`GITHUB_TOKEN`), reused across projects that don't need their own.

This is a **template**, not a live instance, so it does not ship a real encrypted
`github-token` secret. `secrets/engine/github-token.example.yaml` is a plaintext
shape reference only (never SOPS-encrypted, never referenced by any generator,
never applied by ArgoCD). To adopt this template for a real cluster:

1. Create `secrets/engine/github-token.enc.yaml`, SOPS-encrypted, matching the
   `github-token.example.yaml` shape (a K8s `Secret` named `github-token` with
   `stringData.GITHUB_TOKEN` set to a real PAT).
2. Add `- ../../../secrets/engine/github-token.enc.yaml` to
   `clusters/ops/engine-secrets/secret-generator.yaml`.

Without both steps, projects whose `tokenSecret: github-token` resolve against a
Secret that doesn't exist.

## Why git, not a database

Onboarding is a reviewable PR; a wiped Postgres does not lose the registry; and there is no
runtime service in the resolution path. See `docs/superpowers/specs/2026-07-24-projects-as-gitops-design.md`.
