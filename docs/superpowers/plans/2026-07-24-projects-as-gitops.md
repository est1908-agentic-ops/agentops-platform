# Projects as GitOps — Implementation Plan (Phase 1: platform authoring surface)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give the platform (template) repo the git-owned surface for defining a project — a `clusters/ops/projects/<project>/` convention (`project.yaml` wiring + verbatim `agentops.json`), a validation guard, and an onboarding skill/docs — without yet touching any runtime wiring.

**Architecture:** Purely **additive** scaffolding in *this* repo only (the template; it syncs to no cluster — the live cluster runs off the separate `agentops-platform-homelab` repo). Nothing here changes how ArgoCD or the engine behave: the new files are inert until Phase 2's wiring (a separate, gated plan) reads them. This keeps a large cross-repo change from becoming a flag-day and lets every task be verified locally.

**Tech Stack:** GitOps YAML/JSON manifests, Kustomize, KSOPS (age/SOPS), a bash validation script, a `.claude` markdown skill. Design: `docs/superpowers/specs/2026-07-24-projects-as-gitops-design.md`.

## Global Constraints

- **Vocabulary is `project`, never `product`** (matches the engine's product→project rename). The stale empty `clusters/ops/products/` dir is renamed to `clusters/ops/projects/`.
- **Any ArgoCD `Application`/`ApplicationSet` repoURL must use the HTTPS form** `https://github.com/est1908-agentic-ops/agentops-platform.git` — never `git@github.com:...` (`scripts/validate-manifests.sh` check 1 enforces this). Phase 1 adds no new Application, so this is a review guard only.
- **Files under `secrets/` are SOPS-encrypted; only `*.example.yaml` shape files may be plaintext** and must never be referenced by a KSOPS `secret-generator.yaml` (validate check 2 fails on a referenced missing/omitted enc file).
- **This plan touches only this repo.** No changes to `agentops-engine` and no changes to `agentops-platform-homelab` (those are Phase 2 / operator-run, see "Out of scope").
- **Local tooling available:** `kustomize`, `sops`, `age`, `jq`. **Absent:** `kubectl`, `yq` — do not write verification steps that need them.

## File Structure

- `clusters/ops/projects/example/project.yaml` — **create.** Sample project wiring (platform-side fields only).
- `clusters/ops/projects/example/agentops.json` — **create.** Sample verbatim project config (the artifact a target repo would carry).
- `clusters/ops/products/.gitkeep` — **delete** (rename the empty dir to `projects/`).
- `scripts/validate-manifests.sh` — **modify.** Add check 4: every `clusters/ops/projects/*/agentops.json` is valid JSON.
- `.claude/skills/add-project/SKILL.md` — **create.** Onboarding skill: scaffold a project dir + token-secret stub + PR.
- `docs/PROJECTS.md` — **create.** The projects-as-GitOps convention, referenced from README.
- `README.md` — **modify.** Layout block `products/` → `projects/`; link to `docs/PROJECTS.md`.

---

### Task 1: `projects/` structure + example project

**Files:**
- Create: `clusters/ops/projects/example/agentops.json`
- Create: `clusters/ops/projects/example/project.yaml`
- Delete: `clusters/ops/products/.gitkeep`
- Modify: `README.md` (Layout block)

**Interfaces:**
- Produces: the `clusters/ops/projects/<project>/{project.yaml, agentops.json}` layout that Task 2 (validation), Task 3 (skill), Task 4 (docs), and all of Phase 2 depend on. `project.yaml` fields: `project` (string, unique slug), `repo` (string, `owner/repo`), `tokenSecret` (string, K8s Secret name), optional `taskQueue` (string), optional `externalSecretRefs` (string[]).

- [ ] **Step 1: Create the example project config (verbatim `agentops.json`)**

Create `clusters/ops/projects/example/agentops.json` — a minimal, real `ProjectConfig` (the same shape a repo carries in its own `.agentops/agentops.json`; this sample is copied from `agentops-engine/docs/project-worker/agentops.json`):

```json
{
  "agents": [
    {
      "name": "rollbar-monitor",
      "workflow": "rollbarMonitor",
      "schedule": "continuous",
      "input": { "repo": "acme/web", "project": "acme", "autoFix": false },
      "enabled": true
    }
  ],
  "worker": {
    "image": "gitactions.est1908.top/acme/agentops-worker:abc1234",
    "externalSecrets": ["rollbar-token"]
  }
}
```

- [ ] **Step 2: Create the example project wiring (`project.yaml`)**

Create `clusters/ops/projects/example/project.yaml`:

```yaml
# SAMPLE project definition. Copy this directory to clusters/ops/projects/<your-project>/,
# edit the fields, and replace agentops.json with your project's config (or delete
# agentops.json to have the engine read it from the target repo instead).
#
# This file is platform-side WIRING only. The project's behavior config lives in the
# sibling agentops.json (native format, byte-for-byte what the target repo would carry).
project: example
repo: acme/web
# Name of the K8s Secret holding this project's GitHub token. Create it as a SOPS
# secret under secrets/projects/<project>/github-token.enc.yaml, or point multiple
# projects at one shared token. (Wired into a generator in Phase 2.)
tokenSecret: github-token
# Optional. Mirrors agentops.json .worker fields so the Phase 2 ApplicationSet
# git-files generator can read them from one file. Omit lines you don't need.
externalSecretRefs: ["rollbar-token"]
```

- [ ] **Step 3: Remove the stale empty `products/` dir**

Run:
```bash
git rm clusters/ops/products/.gitkeep
```
Expected: the file is staged for deletion. (The dir held only `.gitkeep` and is referenced by no kustomization.)

- [ ] **Step 4: Update the README Layout block**

In `README.md`, in the fenced Layout block, replace the `products/` line:
```
  products/                 # registry of product deployments (empty for now)
```
with:
```
  projects/                 # one dir per managed project: project.yaml (wiring)
                            #   + agentops.json (config). See docs/PROJECTS.md
```

- [ ] **Step 5: Verify the config parses and manifests still validate**

Run:
```bash
jq -e . clusters/ops/projects/example/agentops.json >/dev/null && echo "agentops.json OK"
./scripts/validate-manifests.sh
```
Expected: `agentops.json OK`, then `All manifest checks passed.` (exit 0).

- [ ] **Step 6: Commit**

```bash
git add clusters/ops/projects/example README.md
git add -A clusters/ops/products
git commit -m "feat(projects): add clusters/ops/projects convention + example project"
```

---

### Task 2: `agentops.json` validation check

**Files:**
- Modify: `scripts/validate-manifests.sh` (append check 4, before the final summary block at lines 65–71)

**Interfaces:**
- Consumes: the `clusters/ops/projects/*/agentops.json` layout from Task 1.
- Produces: CI/local guard that a malformed `agentops.json` fails the build before ArgoCD ever renders it.

- [ ] **Step 1: Write the failing test (a deliberately broken fixture)**

Create a throwaway broken config and run the current script (which has no check yet, so it will pass — that's the "before"):
```bash
mkdir -p clusters/ops/projects/_bad_fixture
printf '{ this is not json' > clusters/ops/projects/_bad_fixture/agentops.json
./scripts/validate-manifests.sh; echo "exit=$?"
```
Expected now: `All manifest checks passed.` `exit=0` — i.e. the broken file is **not** caught yet. This is the gap the check closes.

- [ ] **Step 2: Add check 4 to the script**

In `scripts/validate-manifests.sh`, insert this block immediately before the final `echo` / summary (`if [ "$fail" -eq 0 ]; then` at line ~66):

```bash
echo
echo "== check 4: every project agentops.json is valid JSON =="
shopt -s nullglob
any_project_config=0
for cfg in clusters/ops/projects/*/agentops.json; do
  any_project_config=1
  if jq -e . "$cfg" >/dev/null 2>&1; then
    echo "OK: $cfg parses"
  else
    echo "ERROR: $cfg is not valid JSON" >&2
    fail=1
  fi
done
if [ "$any_project_config" -eq 0 ]; then
  echo "OK: no project agentops.json files to check"
fi
```

- [ ] **Step 3: Run the script — the broken fixture must now fail it**

Run:
```bash
./scripts/validate-manifests.sh; echo "exit=$?"
```
Expected: an `ERROR: clusters/ops/projects/_bad_fixture/agentops.json is not valid JSON` line, `Manifest validation FAILED`, `exit=1`.

- [ ] **Step 4: Remove the fixture and confirm the real tree passes**

Run:
```bash
rm -rf clusters/ops/projects/_bad_fixture
./scripts/validate-manifests.sh; echo "exit=$?"
```
Expected: `OK: clusters/ops/projects/example/agentops.json parses`, `All manifest checks passed.`, `exit=0`.

- [ ] **Step 5: Commit**

```bash
git add scripts/validate-manifests.sh
git commit -m "feat(validate): reject malformed project agentops.json"
```

---

### Task 3: `add-project` onboarding skill

**Files:**
- Create: `.claude/skills/add-project/SKILL.md`

**Interfaces:**
- Consumes: the Task 1 layout + the `project.yaml` field set.
- Produces: a repeatable, agent-executable onboarding path (the read-only-console model's replacement for `POST /api/projects`).

- [ ] **Step 1: Write the skill**

Create `.claude/skills/add-project/SKILL.md`:

```markdown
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
```

- [ ] **Step 2: Verify the skill file is well-formed**

Run:
```bash
head -4 .claude/skills/add-project/SKILL.md
```
Expected: the YAML frontmatter (`---`, `name: add-project`, `description: ...`, `---`).

- [ ] **Step 3: Commit**

```bash
git add .claude/skills/add-project/SKILL.md
git commit -m "feat(projects): add add-project onboarding skill"
```

---

### Task 4: `docs/PROJECTS.md` + README link

**Files:**
- Create: `docs/PROJECTS.md`
- Modify: `README.md` (add a link near the Layout block)

**Interfaces:**
- Consumes: everything from Tasks 1–3.
- Produces: the human-facing reference for the convention.

- [ ] **Step 1: Write `docs/PROJECTS.md`**

Create `docs/PROJECTS.md`:

```markdown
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
```

- [ ] **Step 2: Link it from README**

In `README.md`, immediately after the closing ``` of the Layout fenced block, add:

```markdown

See [docs/PROJECTS.md](docs/PROJECTS.md) for how to define and onboard a managed project.
```

- [ ] **Step 3: Verify links resolve**

Run:
```bash
test -f docs/PROJECTS.md && grep -q "docs/PROJECTS.md" README.md && echo "docs OK"
```
Expected: `docs OK`.

- [ ] **Step 4: Commit**

```bash
git add docs/PROJECTS.md README.md
git commit -m "docs(projects): document the projects-as-GitOps convention"
```

---

## Out of scope — follow-on plans (gated, NOT in this plan)

These are deliberately excluded because they couple to the engine's runtime contract and/or touch the **live** homelab cluster. Each needs its own plan; they must land homelab-first (per the spec's no-fallback migration, §5).

1. **Homelab DB→git migration** (operator-run): run the extraction prompt on the cluster host, generate homelab's `clusters/ops/projects/**`, create the token secrets. Gated on live DB access.
2. **Platform runtime wiring** (co-lands with 3): `managed-projects` ConfigMap generator + engine mount; `project-workers/applicationset.yaml` → git-files generator; delete `plugin-configmap.yaml`; remove `argocd-plugin-token` / `control-crud-token` / `project-credential-key` from `engine-secrets`; drop crypto/CRUD/plugin-token values from `engine/values.yaml`; add a `tokenSecret`-resolves validation check; `secrets/projects/` KSOPS generator.
3. **Engine resolver change** (`agentops-engine`, live-affecting): read project defs from the mounted ConfigMap instead of Postgres across gateway/worker/cli/ports; remove control CRUD, the gateway plugin route, the crypto, and the `managed_projects` store; then drop the table.
4. **Console read-only** + docs reframe for adopters.

## Self-Review

- **Spec coverage (§ Design):** §1 unit → Tasks 1/4; §3 credentials (SOPS pattern, docs) → Tasks 1/3/4 (generator wiring deferred to Phase 2 as it needs real secrets); §4 console read-only → Phase 2; §2 consumers (ApplicationSet, ConfigMap) → Phase 2; §5 migration → Out-of-scope #1; §6 scope → split across Phase 1 / Out-of-scope. Phase 1 covers the git-owned *authoring surface + guardrail + onboarding*; the runtime cutover is explicitly Phase 2. No Phase-1 spec requirement is left without a task.
- **Placeholder scan:** every step has concrete file content or an exact command; no TBD/TODO-as-work (the one `TODO(operator)` is intended sample copy).
- **Type consistency:** `project.yaml` field names (`project`, `repo`, `tokenSecret`, `taskQueue`, `externalSecretRefs`) are identical across Tasks 1, 3, and 4 and match the spec's §1 block.
