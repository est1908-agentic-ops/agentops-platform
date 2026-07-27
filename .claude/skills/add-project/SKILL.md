---
name: add-project
description: Use when onboarding a new managed project to this AgentOps platform repo — scaffolds clusters/ops/projects/<project>/ (project.yaml + optional agentops.json + optional worker.yaml), registers it in the managed-projects ConfigMap, stubs the SOPS token secret, and opens the PR. Replaces the retired console /api/projects CRUD.
---

# Add a managed project

Onboarding a project is a PR against this platform repo — never a console/DB write.

## Steps

1. **Gather** the project slug (short, unique, kebab-case), the `owner/repo`, and whether
   the project's config will live here (default) or be read from the target repo.

2. **Scaffold the directory** by copying the sample:
   `cp -r clusters/ops/projects/example clusters/ops/projects/<project>/`

3. **Edit `clusters/ops/projects/<project>/project.yaml`:** set `project` and `repo`.
   Set `tokenSecret` to the K8s Secret name holding this project's GitHub token
   (default `github-token`, or a shared token).

4. **Config:** replace `clusters/ops/projects/<project>/agentops.json` with the project's
   real config (native `agentops.json` format — the same file the repo would carry).
   If the repo already carries its own `.agentops/agentops.json` and you want to use that,
   **delete** this `agentops.json` instead; the engine falls back to reading it from the repo.

5. **Optional Tier-2 worker:** if the project needs its own dedicated worker
   Deployment, edit `clusters/ops/projects/<project>/worker.yaml` — set `image`
   (required), and `taskQueue` / `replicas` / `externalSecretRefs` only if the
   project needs non-default values (mirror the `agentops.json` `.worker` block).
   The `project-workers` ApplicationSet deploys one `project-worker-<project>`
   release per `worker.yaml` file it finds. If the project has no Tier-2 worker,
   **delete** `worker.yaml` instead.

6. **Register the project in the `managed-projects` ConfigMap:** append its
   `project.yaml` (and `agentops.json`, if kept) to
   `clusters/ops/projects/kustomization.yaml`'s `configMapGenerator` `files` list:
   ```yaml
   - <project>__project.yaml=<project>/project.yaml
   - <project>__agentops.json=<project>/agentops.json
   ```
   Do **not** add `worker.yaml` there — the ApplicationSet reads that file directly
   and the engine's ConfigMap doesn't need it.
   `./scripts/validate-manifests.sh` fails if a project's files exist on disk but
   aren't listed here.

7. **Token secret (operator step — never handled by an agent):** create
   `secrets/projects/<project>/github-token.enc.yaml` as a SOPS-encrypted secret whose
   name matches `tokenSecret`, then wire it into a kustomize secret-generator that
   decrypts it into the target namespace (see docs/PROJECTS.md's shared
   `github-token` section for the default, cluster-wide path).
   Never put a plaintext token in the repo or in an agent transcript.

8. **Validate:** `./scripts/validate-manifests.sh` must pass.

9. **Open the PR** (this repo merges via PR; there is no other path to the cluster).
   Title: `feat(projects): onboard <project>`. In the body, note whether the token secret
   still needs creating.
