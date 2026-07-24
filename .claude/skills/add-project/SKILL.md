---
name: add-project
description: Use when onboarding a new managed project to this AgentOps platform repo — scaffolds clusters/ops/projects/<project>/ (project.yaml + agentops.json), stubs the SOPS token secret, and opens the PR. Replaces the retired console /api/projects CRUD.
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
   (default `github-token`, or a shared token). Set `taskQueue` / `externalSecretRefs`
   only if the project needs them (mirror the agentops.json `.worker` block).

4. **Config:** replace `clusters/ops/projects/<project>/agentops.json` with the project's
   real config (native `agentops.json` format — the same file the repo would carry).
   If the repo already carries its own `.agentops/agentops.json` and you want to use that,
   **delete** this `agentops.json` instead; the engine falls back to reading it from the repo.

5. **Token secret (operator step — never handled by an agent):** create
   `secrets/projects/<project>/github-token.enc.yaml` as a SOPS-encrypted secret whose
   name matches `tokenSecret`, then wire it into the project secret generator (Phase 2).
   Never put a plaintext token in the repo or in an agent transcript.

6. **Validate:** `./scripts/validate-manifests.sh` must pass.

7. **Open the PR** (this repo merges via PR; there is no other path to the cluster).
   Title: `feat(projects): onboard <project>`. In the body, note whether the token secret
   still needs creating.
