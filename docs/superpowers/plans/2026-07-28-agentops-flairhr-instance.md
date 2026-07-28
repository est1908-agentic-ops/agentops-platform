# flair.hr AgentOps Instance (S2) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Author `flair-hr/agentops-platform-flairhr` — a template instance carrying both flair repos as managed projects, with a Tier-2 `rollbarMonitor` worker (source hosted in this platform repo) that polls Rollbar and files deduplicated Linear issues.

**Architecture:** Snapshot the `agentops-platform` template into the new repo, scrub its identity, drop the lab-only components, and add two project directories. `employee-hub-monorepo` is Tier-2: a `workers/employee-hub/` TypeScript package builds a container that polls `proj-employee-hub-monorepo`, running a workflow adapted from the engine's reference. Its two activities hold the project's own secrets (Rollbar read token, Linear API token) so no engine change is needed — `LinearTrackerPort.createIssue` is unimplemented, and this route sidesteps it entirely.

**Tech Stack:** ArgoCD + Kustomize + Helm (OCI charts from public GHCR), SOPS/age, Temporal `@temporalio/*` ^1.11.0, `@agentic-ops/engine-sdk` ^0.1.3 (public on npm), Node 22, npm, GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-07-28-agentops-flairhr-instance-design.md` — section references below (§N) point there.

## Global Constraints

- **Every ArgoCD `repoURL` must be `https://github.com/flair-hr/agentops-platform-flairhr.git`.** The `git@github.com:` form makes ArgoCD fail `authentication required: Repository not found`, and the app silently stops reconciling while health may still read Healthy. The SSH URL is correct only as the local git remote.
- **Registry is already `ghcr.io/est1908-agentic-ops`** — S1 landed in the template (`agentops-platform` PR #29). Verify, do not re-point.
- **Chart pins:** `engine` and `project-worker` both at `0.0.0-ea577b08c76115d76a46989bb03b191eff6dcbbf` (first post-S1 dual-push). Do not lower — `imagePullSecretName: ""` requires the S1 `imagePullSecrets` guard.
- **No real secrets in the repo, ever.** Only `*.example.yaml` shape references. Tokens are S3 operator steps and must never appear in a commit or an agent transcript.
- **Public base hosts:** primary `agentops.flair.hr`, alias `agentic-ops.flairhr.est1908.top`. One TLS Certificate **per host**, never one spanning both.
- **Worker image:** `ghcr.io/flair-hr/agentops-worker-employee-hub`.
- **Task queue:** `proj-employee-hub-monorepo`. Never set `taskQueue` in `agentops.json` — `resolveAgentQueue` derives it, and setting it in one place and not the other yields a workflow that starts and never runs.
- **`rollbarMonitor` must stay outside `BUILTIN_WORKFLOWS`** (`devCycle`, `whiteboxBugHunt`, `platform`) or it routes to `ENGINE_QUEUE` where nothing has the code.
- **Determinism in the workflow module:** no I/O, no `Date.now()`, no `Math.random()`, no direct timers. All I/O through activities; cursor state rides `continueAsNew`'s carry argument.
- **`./scripts/validate-manifests.sh` must pass** before every commit that touches `clusters/`.

---

## File Structure

**New repo `flair-hr/agentops-platform-flairhr`**, seeded from `agentops-platform@<template-main>`:

| Path | Responsibility |
|---|---|
| `clusters/ops/projects/employee-hub-monorepo/project.yaml` | Platform wiring: slug, repo, tokenSecret |
| `clusters/ops/projects/employee-hub-monorepo/agentops.json` | Engine config: the `rollbar-monitor` agent + `worker` block |
| `clusters/ops/projects/employee-hub-monorepo/worker.yaml` | Tier-2 marker read by the `project-workers` ApplicationSet |
| `clusters/ops/projects/salesforce-package/project.yaml` | Wiring only — no agents this round |
| `clusters/ops/projects/kustomization.yaml` | ConfigMap registration (3 entries) |
| `workers/employee-hub/package.json` | Worker package deps + scripts |
| `workers/employee-hub/tsconfig.json` | TS config |
| `workers/employee-hub/Dockerfile` | Container whose entrypoint runs `agentops/worker.ts` |
| `workers/employee-hub/agentops/worker.ts` | `createEngineWorker` bootstrap; registers workflow + activities |
| `workers/employee-hub/agentops/activities/rollbar-fetch.ts` | Rollbar polling; holds `ROLLBAR_ACCESS_TOKEN` |
| `workers/employee-hub/agentops/activities/linear-create-issue.ts` | Linear create + fingerprint dedupe; holds `LINEAR_API_TOKEN` |
| `workers/employee-hub/agentops/workflows/rollbar-monitor.ts` | Orchestration only, deterministic |
| `workers/employee-hub/agentops/**/*.test.ts` | Vitest unit tests |
| `.github/workflows/worker-employee-hub.yaml` | Build/push image, write the tag into both consumers |
| `CLAUDE.md` | Instance rules: the code-in-GitOps divergence, the targetRevision hazard |

**Deleted from the snapshot:** `clusters/ops/platform/{technitium,step-ca,mailpit}/`, `clusters/ops/projects/example/`.

---

## Task 1: Instantiate the repo

**Files:**
- Create: the whole repo contents on `main` (template snapshot), then branch `feat/flairhr-instance`
- Create: `docs/superpowers/specs/2026-07-28-agentops-flairhr-instance-design.md` (moved in)
- Create: `docs/superpowers/plans/2026-07-28-agentops-flairhr-instance.md` (this file, moved in)

**Interfaces:**
- Produces: a git checkout at `~/work/flair/agentops-platform-flairhr` on branch `feat/flairhr-instance`, whose `main` is a verbatim template snapshot. Every later task commits to that branch.

- [ ] **Step 1: Confirm the target repo is still empty**

```bash
GH_TOKEN=$(gh auth token --user artem-kireev-flair) \
  gh api repos/flair-hr/agentops-platform-flairhr --jq '{default_branch,size,private}'
```

Expected: `{"default_branch":"main","size":0,"private":true}`. If `size` is non-zero, stop — someone has pushed; reconcile before continuing.

- [ ] **Step 2: Create the snapshot working copy**

```bash
cd ~/work/flair
git clone --depth 1 --branch main \
  git@github-est1908:est1908-agentic-ops/agentops-platform.git agentops-platform-flairhr
cd agentops-platform-flairhr
rm -rf .git
git init -b main
git remote add origin git@github.com:flair-hr/agentops-platform-flairhr.git
```

Verbatim snapshot, no fork relationship (§3): a company org should not fork a personal private repo, and forks invite accidental cross-org PRs.

- [ ] **Step 3: Drop the template's own history-specific docs**

```bash
rm -f docs/simplification-audit-2026-07-15.md
```

That file audits the template's own evolution and means nothing in an instance. Keep everything else under `docs/superpowers/` — those specs are the design record the instance inherits.

- [ ] **Step 4: Commit the snapshot to `main` and push**

```bash
TEMPLATE_SHA=$(git -C ~/work/flair/agentops-platform ls-remote origin main | cut -f1)
git add -A
git commit -m "chore: instantiate from agentops-platform @ ${TEMPLATE_SHA}"
git push -u origin main
```

- [ ] **Step 5: Move the spec and this plan in, on a working branch**

```bash
git checkout -b feat/flairhr-instance
cp ~/work/flair/agentops-platform/docs/superpowers/specs/2026-07-28-agentops-flairhr-instance-design.md \
   docs/superpowers/specs/
cp ~/work/flair/agentops-platform/docs/superpowers/plans/2026-07-28-agentops-flairhr-instance.md \
   docs/superpowers/plans/
git add docs/superpowers
git commit -m "docs: carry the flair instance spec + plan into the instance repo"
```

- [ ] **Step 6: Remove them from the template**

The spec's own header says this: flair-specific content must not ship to template adopters.

```bash
cd ~/work/flair/agentops-platform
git checkout -b chore/remove-flair-spec origin/main
git rm docs/superpowers/specs/2026-07-28-agentops-flairhr-instance-design.md \
       docs/superpowers/plans/2026-07-28-agentops-flairhr-instance.md
git commit -m "docs: move the flair instance spec + plan to agentops-platform-flairhr

Instance-specific content does not belong in a repo intended to go public as a
distributable template. Now lives in flair-hr/agentops-platform-flairhr."
git push -u origin chore/remove-flair-spec
gh pr create --base main --head chore/remove-flair-spec \
  --title "docs: move the flair instance spec + plan out of the template" \
  --body "They now live in flair-hr/agentops-platform-flairhr. Instance-specific content should not ship to template adopters."
cd ~/work/flair/agentops-platform-flairhr
```

---

## Task 2: Identity scrub

**Files:**
- Modify: `bootstrap/root-app.yaml`, every `clusters/**/application.yaml` and `applicationset.yaml` carrying a git `repoURL`
- Modify: `.sops.yaml`
- Modify: `scripts/validate-manifests.sh:29` and its error message
- Modify: `README.md`

**Interfaces:**
- Produces: a repo where `grep -rn "est1908-agentic-ops" clusters/ bootstrap/` returns nothing, and `validate-manifests.sh` check 1 actually guards the flair org.

- [ ] **Step 1: Write the failing check**

`validate-manifests.sh` check 1 greps for `git@github\.com:est1908-agentic-ops`. In this repo that pattern can never match, so an SSH `git@github.com:flair-hr/...` repoURL passes CI — the exact mistake the check exists to catch, with false confidence attached. Prove it:

```bash
printf '\n# temporary\n#   repoURL: "git@github.com:flair-hr/agentops-platform-flairhr.git"\n' \
  >> clusters/ops/engine/application.yaml
./scripts/validate-manifests.sh | grep -E "check 1|OK: no SSH"
```

Expected: `OK: no SSH GitHub repoURLs` — the bug. The check passes on an SSH flair URL.

- [ ] **Step 2: Generalise the check to any GitHub SSH URL**

In `scripts/validate-manifests.sh`, replace the check-1 grep and message:

```bash
echo "== check 1: ArgoCD Application repoURLs use the HTTPS URL =="
if matches=$(grep -rnE "repoURL:[[:space:]]*[\"']?git@github\.com:" \
      --include="*.yaml" clusters/ bootstrap/); then
  {
    echo "ERROR: SSH GitHub repoURL(s) found (ArgoCD has a token-based HTTPS credential only):"
    echo "$matches"
    echo "  -> use https://github.com/flair-hr/agentops-platform-flairhr.git"
  } >&2
  fail=1
else
  echo "OK: no SSH GitHub repoURLs"
fi
```

Matching any `git@github.com:` owner is strictly stronger than naming one org, and cannot rot when the org changes.

- [ ] **Step 3: Run the check to verify it now fails**

```bash
./scripts/validate-manifests.sh | grep -E "check 1|ERROR: SSH"
```

Expected: `ERROR: SSH GitHub repoURL(s) found` naming `clusters/ops/engine/application.yaml`.

- [ ] **Step 4: Remove the probe and confirm green**

```bash
git checkout clusters/ops/engine/application.yaml
./scripts/validate-manifests.sh | tail -2
```

Expected: `All manifest checks passed.`

- [ ] **Step 5: Rewrite every git repoURL**

```bash
grep -rl "est1908-agentic-ops/agentops-platform" --include="*.yaml" clusters/ bootstrap/ \
  | xargs sed -i '' 's|https://github.com/est1908-agentic-ops/agentops-platform.git|https://github.com/flair-hr/agentops-platform-flairhr.git|g'
grep -rn "repoURL" --include="*.yaml" clusters/ bootstrap/ | grep -v 'https://github.com/flair-hr' | grep -v 'oci://'
```

Expected: the last command prints nothing. Only `oci://ghcr.io/...` chart sources are exempt — they are registry-based and correctly do not match.

- [ ] **Step 6: Replace the age recipient with a placeholder**

In `.sops.yaml`, replace the `age:` value:

```yaml
creation_rules:
  - path_regex: ^secrets/.*\.(yaml|yml|json|env)$
    # Placeholder. Generate the instance's own age key in S3 and replace this
    # before creating any *.enc.yaml — SOPS will encrypt to whatever is here.
    age: "__FLAIR_AGE_RECIPIENT__"
```

The path rules are unchanged: everything under `secrets/` must be encrypted. No `*.enc.yaml` can be created until this is real.

- [ ] **Step 7: Verify no real secrets came along**

```bash
find secrets -name '*.enc.yaml' | head
```

Expected: no output. The template ships only `*.example.yaml` shape references, so a non-empty result means a real encrypted secret was inherited and must be deleted.

- [ ] **Step 8: Retitle the README**

Replace the first heading and the repo-identity sentence:

```markdown
# agentops-platform-flairhr

flair.hr's [Agentic Ops](https://github.com/est1908-agentic-ops/agentops-platform) instance — a self-hosted platform where AI coding agents pick up work, implement, review, open PRs, and monitor production.

Instantiated from the `agentops-platform` template. This repo is the **state** of flair's cluster: everything ArgoCD deploys and reconciles.
```

- [ ] **Step 9: Validate and commit**

```bash
./scripts/validate-manifests.sh | tail -2
git add -A
git commit -m "chore: scrub template identity for the flair instance

- every git repoURL -> https://github.com/flair-hr/agentops-platform-flairhr.git
- validate-manifests check 1 now matches ANY git@github.com: owner. Naming one
  org meant an SSH flair URL passed the very check meant to catch it.
- .sops.yaml recipient -> __FLAIR_AGE_RECIPIENT__ placeholder"
```

---

## Task 3: Drop lab-only components and wire dual-host DNS/TLS

**Files:**
- Delete: `clusters/ops/platform/technitium/`, `clusters/ops/platform/step-ca/`, `clusters/ops/platform/mailpit/`
- Modify: `clusters/ops/kustomization.yaml`
- Modify: `clusters/ops/platform/grafana/values.yaml`, `clusters/ops/platform/temporal/values.yaml`, `clusters/ops/engine/values.yaml`
- Modify: `scripts/configure-technitium-dns.sh` (delete), `docs/DEPLOY.md`, `docs/BOOTSTRAP.md`

**Interfaces:**
- Produces: hostnames `agentops.flair.hr` + `agentic-ops.flairhr.est1908.top` with per-host TLS secrets, consumed by nothing else in this plan.

- [ ] **Step 1: Delete the components and their DNS script**

```bash
git rm -r clusters/ops/platform/technitium clusters/ops/platform/step-ca clusters/ops/platform/mailpit
git rm scripts/configure-technitium-dns.sh
```

Technitium and step-ca serve the `*.lab` internal zone on a single node; this instance uses real public DNS and Let's Encrypt. MailPit is an SMTP sink with no consumer here.

- [ ] **Step 2: Deregister them from the root kustomization**

In `clusters/ops/kustomization.yaml`, remove exactly these three lines:

```yaml
  - platform/step-ca/application.yaml
  - platform/technitium/application.yaml
  - platform/mailpit/application.yaml
```

- [ ] **Step 3: Verify nothing still references them**

```bash
grep -rn "technitium\|step-ca\|mailpit\|\.lab" --include="*.yaml" clusters/ bootstrap/
```

Expected: no output. A leftover `step-ca` ClusterIssuer reference in an ingress annotation would leave that ingress unable to issue certs.

- [ ] **Step 4: Replace Grafana's hosts with per-host TLS**

In `clusters/ops/platform/grafana/values.yaml`, replace the ingress `hosts`/`tls` block:

```yaml
  hosts:
    - grafana.agentops.flair.hr
    - grafana.agentic-ops.flairhr.est1908.top
  tls:
    # One Certificate PER HOST, deliberately. With both names on a single
    # Certificate, Let's Encrypt HTTP-01 must satisfy every name — so while
    # grafana.agentops.flair.hr has no A record the whole issuance fails and the
    # working alias loses TLS too.
    - secretName: grafana-flair-tls
      hosts:
        - grafana.agentops.flair.hr
    - secretName: grafana-alias-tls
      hosts:
        - grafana.agentic-ops.flairhr.est1908.top
```

- [ ] **Step 5: Replace Temporal's hosts**

In `clusters/ops/platform/temporal/values.yaml`, replace the existing `temporal.lab` / `temporal.agentic-ops.est1908.top` host list and its `tls` block with:

```yaml
      - "temporal.agentops.flair.hr"
      - "temporal.agentic-ops.flairhr.est1908.top"
      tls:
        - secretName: temporal-flair-tls
          hosts:
            - "temporal.agentops.flair.hr"
        - secretName: temporal-alias-tls
          hosts:
            - "temporal.agentic-ops.flairhr.est1908.top"
```

Match the surrounding indentation in that file — the Temporal chart nests its ingress config deeper than Grafana's.

- [ ] **Step 6: Set the engine's gateway and console to the ALIAS host only**

The engine chart takes **one host per ingress**. `charts/engine/templates/gateway-ingress.yaml` reads a single `.Values.gateway.ingress.host` and hardcodes `secretName: {{ .Release.Name }}-gateway-tls`; `control-ingress.yaml` is the same shape. There is no `extraHosts` and no list-valued `tls`, so the two-host/two-certificate arrangement used for Grafana and Temporal **cannot be expressed in values here**. Do not write values the chart ignores — they render nothing and fail silently.

Use the alias, which resolves today. `agentops.flair.hr` has no A records yet, so it could not obtain a certificate even if the chart allowed it.

```yaml
gateway:
  ingress:
    enabled: true
    clusterIssuer: letsencrypt-prod
    host: agentic-ops.flairhr.est1908.top

control:
  ingress:
    enabled: true
    clusterIssuer: letsencrypt-prod
    host: console.agentic-ops.flairhr.est1908.top
```

```yaml
temporalUiBaseUrl: "https://temporal.agentic-ops.flairhr.est1908.top"
```

Adding `agentops.flair.hr` for gateway/console needs the engine chart to accept a host list — a follow-up in `agentops-engine`, tracked in the spec's §6. Grafana and Temporal are upstream charts that already accept host lists, so they carry both hosts from Steps 4–5.

- [ ] **Step 7: Confirm the values match the chart's actual keys**

```bash
grep -nE "\.Values\.(gateway|control)\.ingress\.[a-zA-Z]+" \
  ~/work/flair/agentops-engine/charts/engine/templates/gateway-ingress.yaml \
  ~/work/flair/agentops-engine/charts/engine/templates/control-ingress.yaml \
  | sed 's/.*\.Values\./.Values./' | sort -u
```

Expected: only `.Values.gateway.ingress.{enabled,clusterIssuer,host,…}` and the `control` equivalents. Every key you set in Step 6 must appear in that list; any key that doesn't is silently ignored.

- [ ] **Step 8: Prune the docs**

In `docs/DEPLOY.md` and `docs/BOOTSTRAP.md`, delete the Technitium, step-ca and MailPit phases/sections and any `*.lab` instructions. Add to `docs/DEPLOY.md`'s DNS section:

```markdown
DNS is a flair IT dependency: four A records under `agentops.flair.hr` (or a wildcard `*.agentops.flair.hr` plus the apex) pointing at the cluster's ingress IP. The `agentic-ops.flairhr.est1908.top` alias records are the operator's own and resolve immediately — which is why every ingress carries both hosts with separate certificates.
```

- [ ] **Step 9: Validate and commit**

```bash
./scripts/validate-manifests.sh | tail -2
grep -rn "est1908" clusters/ bootstrap/ | grep -v flairhr.est1908.top | grep -v ghcr.io/est1908-agentic-ops
```

Expected: validation passes; the grep prints nothing (only the alias host and the public registry org may mention `est1908`).

```bash
git add -A
git commit -m "feat(platform): drop lab-only components; dual-host public DNS/TLS

Removes technitium/step-ca/mailpit and the .lab zone they served. Every ingress
now carries agentops.flair.hr plus the agentic-ops.flairhr.est1908.top alias,
with ONE CERTIFICATE PER HOST — a single Certificate spanning both would fail
HTTP-01 entirely while the flair A records are missing, taking the working alias
host's TLS down with it."
```

---

## Task 4: Onboard both managed projects

**Files:**
- Create: `clusters/ops/projects/employee-hub-monorepo/{project.yaml,agentops.json,worker.yaml}`
- Create: `clusters/ops/projects/salesforce-package/project.yaml`
- Modify: `clusters/ops/projects/kustomization.yaml`
- Delete: `clusters/ops/projects/example/`

**Interfaces:**
- Produces: task queue `proj-employee-hub-monorepo`; image ref `ghcr.io/flair-hr/agentops-worker-employee-hub:__IMAGE_TAG__` in two files that Task 9's CI keeps in sync; agent `name: rollbar-monitor`, `workflow: rollbarMonitor`.

- [ ] **Step 1: Create the two project directories**

```bash
mkdir -p clusters/ops/projects/employee-hub-monorepo clusters/ops/projects/salesforce-package
git rm -r clusters/ops/projects/example
```

- [ ] **Step 2: Write `employee-hub-monorepo/project.yaml`**

```yaml
# Platform-side WIRING only. Behaviour config lives in the sibling agentops.json.
project: employee-hub-monorepo
repo: flair-hr/employee-hub-monorepo
# Shared machine-user PAT (S3 operator step). The engine resolves the token from
# the K8s Secret named here, via the K8s API.
tokenSecret: github-token
```

- [ ] **Step 3: Write `employee-hub-monorepo/agentops.json`**

```json
{
  "agents": [
    {
      "name": "rollbar-monitor",
      "workflow": "rollbarMonitor",
      "schedule": "continuous",
      "enabled": false,
      "input": {
        "repo": "flair-hr/employee-hub-monorepo",
        "project": "employee-hub-monorepo",
        "autoFix": false
      }
    }
  ],
  "worker": {
    "image": "ghcr.io/flair-hr/agentops-worker-employee-hub:__IMAGE_TAG__",
    "externalSecrets": ["rollbar-token", "linear-token"]
  }
}
```

Four deliberate choices: `enabled: false` because the image does not exist yet — the reconciler maps a disabled spec to `plan.toPause`, so the Temporal schedule is *created paused*, visible and resumable without a config change. `schedule: "continuous"` because the workflow is a poll loop with `continueAsNew`. `repo`/`project` are explicit because the reconciler injects `repo` only for built-ins. `autoFix: false` keeps `childDevCycle` off — it would otherwise open agent-authored PRs against flair production code for every Rollbar item. No `taskQueue`: `resolveAgentQueue` derives `proj-employee-hub-monorepo`.

Deliberately omitted (§7.1): `image`, `services`, `initCommands`, `fastVerifyCommands`, `fullVerifyCommands`, `autoMerge`, `stages`, `escalation`. `rollbarMonitor` runs no verify commands and needs no project toolchain image; adding them now would be config nothing executes.

- [ ] **Step 4: Write `employee-hub-monorepo/worker.yaml`**

```yaml
# Marks this project Tier-2: the project-workers ApplicationSet (a git-files
# generator over clusters/ops/projects/*/worker.yaml) deploys one
# project-worker-employee-hub-monorepo release for this file.
#
# Mirrors the `worker` block in agentops.json. The native config field is
# .worker.externalSecrets; here it is externalSecretRefs. Task 9's CI writes the
# image tag into BOTH files — they must never drift.
image: ghcr.io/flair-hr/agentops-worker-employee-hub:__IMAGE_TAG__
externalSecretRefs: ["rollbar-token", "linear-token"]
# taskQueue defaults to proj-employee-hub-monorepo; replicas to 1.
```

- [ ] **Step 5: Write `salesforce-package/project.yaml`**

```yaml
# Wiring only. No agentops.json this round: with no agents and no config
# overrides there is nothing to put in one, and omitting it makes the engine fall
# back to reading agentops.json from the target repo — which that repo does not
# carry, so the project resolves with defaults and schedules nothing. That is the
# intended state until bug hunting resumes (spec §10.1).
#
# NOTE: this repo's default branch is `dev`, not main.
project: salesforce-package
repo: flair-hr/salesforce-package
tokenSecret: github-token
```

- [ ] **Step 6: Register the projects in the ConfigMap generator**

Replace the `files:` list in `clusters/ops/projects/kustomization.yaml`:

```yaml
    files:
      - employee-hub-monorepo__project.yaml=employee-hub-monorepo/project.yaml
      - employee-hub-monorepo__agentops.json=employee-hub-monorepo/agentops.json
      - salesforce-package__project.yaml=salesforce-package/project.yaml
```

Three entries, not four: `worker.yaml` is deliberately excluded — the engine never reads it, the ApplicationSet reads it directly. Kustomize cannot glob a directory, so this registration is mandatory.

- [ ] **Step 7: Run validation to prove coverage is enforced**

```bash
./scripts/validate-manifests.sh | grep -E "check 4|check 5|registered|ERROR"
```

Expected: `OK` for both projects' required fields and ConfigMap registration, `OK: clusters/ops/projects/employee-hub-monorepo/agentops.json parses`, no `ERROR`.

- [ ] **Step 8: Prove the coverage check actually catches omission**

```bash
sed -i '' '/salesforce-package__project.yaml/d' clusters/ops/projects/kustomization.yaml
./scripts/validate-manifests.sh | grep -E "ERROR"
```

Expected: an ERROR naming `salesforce-package__project.yaml=` as unlisted. Then restore it:

```bash
git diff clusters/ops/projects/kustomization.yaml   # confirm only that line is missing
git checkout clusters/ops/projects/kustomization.yaml
```

Re-apply Step 6's edit after the checkout, then re-run validation and confirm it passes.

- [ ] **Step 9: Commit**

```bash
./scripts/validate-manifests.sh | tail -2
git add -A
git commit -m "feat(projects): onboard employee-hub-monorepo (Tier-2) + salesforce-package

employee-hub-monorepo runs the continuous rollbarMonitor agent on its own
project worker, enabled:false until the image exists (a disabled spec creates a
PAUSED Temporal schedule, not none). salesforce-package is wiring-only until bug
hunting resumes. Drops the example/ placeholder and its ConfigMap entries."
```

---

## Task 5: Worker package skeleton and container

**Files:**
- Create: `workers/employee-hub/{package.json,tsconfig.json,Dockerfile,.dockerignore,vitest.config.ts}`
- Create: `workers/employee-hub/agentops/worker.ts`
- Create: `workers/employee-hub/agentops/workflows/rollbar-monitor.ts` (minimal, expanded in Task 8)
- Create: `workers/employee-hub/README.md`

**Interfaces:**
- Consumes: nothing from earlier tasks.
- Produces: npm scripts `build`, `typecheck`, `test`; module `agentops/workflows/rollbar-monitor` exporting `rollbarMonitor`; activity registration names `rollbarFetch` and `linearCreateIssue` (implemented in Tasks 6–7).

- [ ] **Step 1: Write `package.json`**

```json
{
  "name": "agentops-worker-employee-hub",
  "private": true,
  "version": "0.0.0",
  "type": "commonjs",
  "engines": { "node": ">=22" },
  "scripts": {
    "typecheck": "tsc --noEmit",
    "build": "tsc",
    "test": "vitest run",
    "start": "node dist/agentops/worker.js"
  },
  "dependencies": {
    "@agentic-ops/engine-sdk": "^0.1.3",
    "@temporalio/activity": "^1.11.0",
    "@temporalio/client": "^1.11.0",
    "@temporalio/common": "^1.11.0",
    "@temporalio/worker": "^1.11.0",
    "@temporalio/workflow": "^1.11.0"
  },
  "devDependencies": {
    "@types/node": "^22.0.0",
    "typescript": "^5.6.0",
    "vitest": "^2.1.0"
  }
}
```

`@agentic-ops/engine-sdk` is public on npm, so no `.npmrc` and no registry auth. Its four `@temporalio/*` peers are `*`, and `^1.11.0` matches what the engine runs. npm rather than pnpm: this repo has no Node tooling at all, and one lockfile format is enough.

- [ ] **Step 2: Write `tsconfig.json`**

```json
{
  "compilerOptions": {
    "target": "ES2022",
    "module": "commonjs",
    "moduleResolution": "node",
    "lib": ["ES2022"],
    "outDir": "dist",
    "rootDir": ".",
    "strict": true,
    "esModuleInterop": true,
    "skipLibCheck": true,
    "declaration": false,
    "sourceMap": true,
    "types": ["node"]
  },
  "include": ["agentops/**/*.ts"],
  "exclude": ["**/*.test.ts", "dist"]
}
```

- [ ] **Step 3: Write `vitest.config.ts`**

```typescript
import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: {
    include: ['agentops/**/*.test.ts'],
    environment: 'node',
  },
});
```

- [ ] **Step 4: Write the minimal workflow so the worker can register something**

`agentops/workflows/rollbar-monitor.ts`:

```typescript
export interface RollbarMonitorInput {
  repo: string;
  project: string;
  autoFix?: boolean;
  /** Inject synthetic findings in tests without calling Rollbar. */
  findings?: RollbarItem[];
}

export interface RollbarItem {
  id: string;
  title: string;
  body: string;
  fingerprint: string;
}

export interface RollbarMonitorCarry {
  cursor: string;
  filed: number;
}

export async function rollbarMonitor(
  input: RollbarMonitorInput,
  carry?: RollbarMonitorCarry,
): Promise<{ filed: number }> {
  void input;
  return { filed: carry?.filed ?? 0 };
}
```

A registrable, deterministic workflow that returns immediately — not a `throw new Error('TODO')`. This lets Task 5 prove the container builds and the worker boots before any business logic exists. Task 8 replaces the body.

- [ ] **Step 5: Write `agentops/worker.ts`**

```typescript
import { createEngineWorker } from '@agentic-ops/engine-sdk/worker';
import { NativeConnection } from '@temporalio/worker';
import * as rollbarFetch from './activities/rollbar-fetch';
import * as linearCreateIssue from './activities/linear-create-issue';

export async function run(): Promise<void> {
  const connection = await NativeConnection.connect({
    address: process.env.TEMPORAL_ADDRESS ?? 'localhost:7233',
  });

  const worker = await createEngineWorker({
    connection,
    namespace: process.env.TEMPORAL_NAMESPACE,
    // PROJECT_TASK_QUEUE is set by the project-worker chart. The literal default
    // is the local-dev fallback and MUST match the chart's proj-<slug> default,
    // or a locally started workflow lands on a queue nothing polls.
    taskQueue: process.env.PROJECT_TASK_QUEUE ?? 'proj-employee-hub-monorepo',
    workflowsPath: require.resolve('./workflows/rollbar-monitor'),
    activities: {
      rollbarFetch: rollbarFetch.rollbarFetch,
      linearCreateIssue: linearCreateIssue.linearCreateIssue,
    },
  });

  await worker.run();
}

if (require.main === module) {
  run().catch((err) => {
    console.error(err);
    process.exit(1);
  });
}
```

- [ ] **Step 6: Create activity stubs so this compiles**

`agentops/activities/rollbar-fetch.ts`:

```typescript
import type { RollbarItem } from '../workflows/rollbar-monitor';

export interface RollbarFetchResult {
  items: RollbarItem[];
  nextCursor: string;
}

export async function rollbarFetch(cursor: string): Promise<RollbarFetchResult> {
  return { items: [], nextCursor: cursor };
}
```

`agentops/activities/linear-create-issue.ts`:

```typescript
export interface LinearCreateIssueRequest {
  title: string;
  body: string;
  fingerprint: string;
}

export interface LinearCreateIssueResult {
  ref: string;
  url: string;
  deduped: boolean;
}

export async function linearCreateIssue(
  req: LinearCreateIssueRequest,
): Promise<LinearCreateIssueResult> {
  void req;
  return { ref: '', url: '', deduped: true };
}
```

Tasks 6 and 7 replace both bodies. The signatures here are the contract those tasks must keep.

- [ ] **Step 7: Install, typecheck, and verify the worker module loads**

```bash
cd workers/employee-hub
npm install
npm run typecheck
npm run build
node -e "const w=require('./dist/agentops/worker.js'); if(typeof w.run!=='function') throw new Error('run not exported'); console.log('worker module OK')"
```

Expected: `worker module OK`. Note this does **not** connect to Temporal — `run()` is not called.

- [ ] **Step 8: Write `.dockerignore`**

```
node_modules
dist
*.log
.env
.env.*
**/*.test.ts
```

- [ ] **Step 9: Write the `Dockerfile`**

```dockerfile
FROM node:22-slim AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci

FROM node:22-slim AS build
WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY package.json package-lock.json tsconfig.json ./
COPY agentops ./agentops
RUN npm run build

FROM node:22-slim AS runtime
WORKDIR /app
ENV NODE_ENV=production
# Prune to production deps so the runtime image carries no typescript/vitest.
COPY package.json package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force
COPY --from=build /app/dist ./dist
USER node
CMD ["node", "dist/agentops/worker.js"]
```

- [ ] **Step 10: Build the image locally and confirm the entrypoint resolves**

```bash
docker build -t agentops-worker-employee-hub:local .
docker run --rm --entrypoint node agentops-worker-employee-hub:local \
  -e "require('/app/dist/agentops/worker.js'); console.log('entrypoint OK')"
```

Expected: `entrypoint OK`. Running the real `CMD` would try to reach Temporal at `localhost:7233` and fail — that is expected and not what this step checks.

- [ ] **Step 11: Write `workers/employee-hub/README.md`**

```markdown
# employee-hub project worker (Tier-2)

Polls Rollbar for new production errors in `flair-hr/employee-hub-monorepo` and files them as deduplicated Linear issues.

**Why this lives in the platform repo, not the product repo.** The engine's reference layout (`agentops-engine/docs/project-worker/`) says to copy it into the project repo. Hosting it here instead leaves `employee-hub-monorepo` completely untouched — no product-team CI changes, no dependency additions, no reviews from that team. The cost is a documented departure from this repo's "config is the state" rule; see the root `CLAUDE.md`.

**Security boundary.** The `project-worker` chart mounts only Temporal connection config plus this project's own `externalSecretRefs` (`rollbar-token`, `linear-token`). No engine credentials, no model tokens, no SCM token reach this pod. Privileged work is requested back through `engineActivities()` / `childDevCycle()`, which run on `ENGINE_QUEUE`. Hosting the source here does not change that — the boundary is enforced by what the chart mounts.

**Layout**

    agentops/
      worker.ts                        createEngineWorker — polls proj-employee-hub-monorepo
      workflows/rollbar-monitor.ts     orchestration only, deterministic
      activities/rollbar-fetch.ts      ROLLBAR_ACCESS_TOKEN
      activities/linear-create-issue.ts LINEAR_API_TOKEN, owns dedupe

**Local development**

    npm install && npm run typecheck && npm test

Tests never reach Rollbar or Linear: `RollbarMonitorInput.findings` injects synthetic items and the activities are mocked.
```

- [ ] **Step 12: Commit**

```bash
cd ../..
git add workers/employee-hub
git commit -m "feat(worker): scaffold the employee-hub Tier-2 project worker

createEngineWorker polling proj-employee-hub-monorepo, a registrable no-op
workflow, activity stubs whose signatures are the contract for the next tasks,
and a multi-stage Dockerfile that prunes dev deps from the runtime image.

@agentic-ops/engine-sdk is public on npm, so no registry auth is needed. npm
rather than pnpm: this repo had no Node tooling and one lockfile format is
enough."
```

---

## Task 6: Rollbar polling activity

**Files:**
- Modify: `workers/employee-hub/agentops/activities/rollbar-fetch.ts`
- Create: `workers/employee-hub/agentops/activities/rollbar-fetch.test.ts`
- Create: `workers/employee-hub/agentops/activities/__fixtures__/rollbar-items.json`

**Interfaces:**
- Consumes: `RollbarItem` from `../workflows/rollbar-monitor`.
- Produces: `rollbarFetch(cursor: string): Promise<RollbarFetchResult>` where `RollbarFetchResult = { items: RollbarItem[]; nextCursor: string }`. `nextCursor` is the highest Rollbar item `id` seen, as a decimal string; `""` means "no cursor yet, start from the newest page".

- [ ] **Step 1: Capture a real response into a fixture**

The engine's reference `rollbarFetch` is a deliberate stub, so the response shape is not yet known in this codebase. Do not guess it. With a Rollbar **read** token for the employee-hub project:

```bash
cd workers/employee-hub
curl -s -H "X-Rollbar-Access-Token: $ROLLBAR_READ_TOKEN" \
  'https://api.rollbar.com/api/1/items/?status=active&limit=5' \
  > agentops/activities/__fixtures__/rollbar-items.json
node -e "
const j=require('./agentops/activities/__fixtures__/rollbar-items.json');
const it=(j.result&&j.result.items)||[];
console.log('err:', j.err, 'items:', it.length);
console.log('keys on item[0]:', it[0]?Object.keys(it[0]).sort().join(', '):'(none)');"
```

Record which of `id`, `counter`, `title`, `level`, `environment`, `total_occurrences`, `last_occurrence_timestamp` are actually present. **Redact nothing structural but scrub any values that look like user data or PII before committing the fixture** — this repo is a company GitOps repo, not a scratchpad.

If no token is available yet, stop this task and pick it up in S3. Tasks 7–11 do not depend on it.

- [ ] **Step 2: Write the failing tests**

`agentops/activities/rollbar-fetch.test.ts`:

```typescript
import { describe, expect, it, vi, beforeEach, afterEach } from 'vitest';
import { rollbarFetch } from './rollbar-fetch';

const item = (id: number, title: string) => ({
  id,
  counter: id,
  title,
  level: 'error',
  environment: 'production',
  total_occurrences: 3,
});

function mockRollbar(items: unknown[]) {
  return vi.fn(async () => ({
    ok: true,
    status: 200,
    json: async () => ({ err: 0, result: { items } }),
  })) as unknown as typeof fetch;
}

describe('rollbarFetch', () => {
  beforeEach(() => {
    process.env.ROLLBAR_ACCESS_TOKEN = 'test-token';
  });
  afterEach(() => {
    delete process.env.ROLLBAR_ACCESS_TOKEN;
    vi.restoreAllMocks();
  });

  it('throws a clear error when the token is missing', async () => {
    delete process.env.ROLLBAR_ACCESS_TOKEN;
    await expect(rollbarFetch('')).rejects.toThrow(/ROLLBAR_ACCESS_TOKEN/);
  });

  it('maps items and returns the highest id as the next cursor', async () => {
    global.fetch = mockRollbar([item(102, 'boom'), item(101, 'kaboom')]);
    const res = await rollbarFetch('');
    expect(res.items.map((i) => i.title)).toEqual(['boom', 'kaboom']);
    expect(res.nextCursor).toBe('102');
    expect(res.items[0].fingerprint).toBe('rollbar-item-102');
  });

  it('filters out items at or below the cursor', async () => {
    global.fetch = mockRollbar([item(102, 'new'), item(100, 'already seen')]);
    const res = await rollbarFetch('100');
    expect(res.items.map((i) => i.title)).toEqual(['new']);
    expect(res.nextCursor).toBe('102');
  });

  it('holds the cursor when nothing is newer', async () => {
    global.fetch = mockRollbar([item(100, 'already seen')]);
    const res = await rollbarFetch('100');
    expect(res.items).toEqual([]);
    expect(res.nextCursor).toBe('100');
  });

  it('throws on a non-zero Rollbar err field', async () => {
    global.fetch = vi.fn(async () => ({
      ok: true,
      status: 200,
      json: async () => ({ err: 1, message: 'invalid access token' }),
    })) as unknown as typeof fetch;
    await expect(rollbarFetch('')).rejects.toThrow(/invalid access token/);
  });
});
```

- [ ] **Step 3: Run the tests to verify they fail**

```bash
npm test -- agentops/activities/rollbar-fetch.test.ts
```

Expected: FAIL — the stub returns `{ items: [], nextCursor: cursor }` and never throws, so the token-missing, mapping, and err-field tests all fail.

- [ ] **Step 4: Implement the activity**

```typescript
import type { RollbarItem } from '../workflows/rollbar-monitor';

export interface RollbarFetchResult {
  items: RollbarItem[];
  nextCursor: string;
}

interface RollbarApiItem {
  id: number;
  counter?: number;
  title?: string;
  level?: string;
  environment?: string;
  total_occurrences?: number;
}

const ITEMS_URL = 'https://api.rollbar.com/api/1/items/?status=active&limit=50';

/**
 * Project-owned activity: holds the Rollbar read token, injected by the
 * project-worker chart's envFrom over the `rollbar-token` Secret.
 *
 * `cursor` is the highest item id already filed, as a decimal string. Rollbar
 * item ids are monotonic per project, so a numeric high-water mark is a stable
 * cursor and needs no timestamp handling (which would also be non-deterministic
 * to reason about across continueAsNew).
 */
export async function rollbarFetch(cursor: string): Promise<RollbarFetchResult> {
  const token = process.env.ROLLBAR_ACCESS_TOKEN;
  if (!token) {
    throw new Error('ROLLBAR_ACCESS_TOKEN is not set on the worker pod');
  }

  const res = await fetch(ITEMS_URL, {
    headers: { 'X-Rollbar-Access-Token': token, Accept: 'application/json' },
  });
  if (!res.ok) {
    throw new Error(`Rollbar items request failed: HTTP ${res.status}`);
  }
  const body = (await res.json()) as {
    err?: number;
    message?: string;
    result?: { items?: RollbarApiItem[] };
  };
  if (body.err) {
    throw new Error(`Rollbar API error: ${body.message ?? 'unknown'}`);
  }

  const since = cursor ? Number(cursor) : 0;
  const api = body.result?.items ?? [];
  const fresh = api.filter((i) => i.id > since);

  const items: RollbarItem[] = fresh.map((i) => ({
    id: String(i.id),
    title: i.title ?? `Rollbar item ${i.id}`,
    body: [
      `Rollbar item [#${i.counter ?? i.id}](https://rollbar.com/item/${i.id}/)`,
      `**Level:** ${i.level ?? 'unknown'}`,
      `**Environment:** ${i.environment ?? 'unknown'}`,
      `**Occurrences:** ${i.total_occurrences ?? 'unknown'}`,
    ].join('\n'),
    // Rollbar already groups occurrences into one item with a stable id, so the
    // item id IS the fingerprint. The activity's job is "have I filed this item
    // before", not clustering.
    fingerprint: `rollbar-item-${i.id}`,
  }));

  const highest = api.reduce((max, i) => (i.id > max ? i.id : max), since);
  return { items, nextCursor: String(highest) };
}
```

- [ ] **Step 5: Run the tests to verify they pass**

```bash
npm test -- agentops/activities/rollbar-fetch.test.ts
npm run typecheck
```

Expected: 5 passed, typecheck clean.

- [ ] **Step 6: Reconcile the implementation against the real fixture**

```bash
node -e "
const j=require('./agentops/activities/__fixtures__/rollbar-items.json');
const need=['id'];
const have=Object.keys((j.result.items||[])[0]||{});
const missing=need.filter(k=>!have.includes(k));
if(missing.length) { console.error('MISSING required fields:', missing.join(', ')); process.exit(1); }
console.log('required fields present; optional seen:', ['counter','title','level','environment','total_occurrences'].filter(k=>have.includes(k)).join(', '));"
```

Expected: `required fields present; …`. If `id` is absent, the cursor design is wrong for this account's API version — fix the mapping and the tests together before continuing. Every optional field is already guarded with `??`.

- [ ] **Step 7: Commit**

```bash
cd ../..
git add workers/employee-hub
git commit -m "feat(worker): implement the Rollbar polling activity

Cursor is the highest item id as a decimal string — Rollbar ids are monotonic
per project, so a numeric high-water mark needs no timestamp reasoning across
continueAsNew. Rollbar already groups occurrences into one item with a stable
id, so the item id IS the fingerprint; the activity answers 'have I filed this
item', not 'how do these cluster'.

Response shape captured from a real API call into a fixture rather than guessed,
with a test asserting the required field is actually present."
```

---

## Task 7: Linear issue-creation activity with dedupe

**Files:**
- Modify: `workers/employee-hub/agentops/activities/linear-create-issue.ts`
- Create: `workers/employee-hub/agentops/activities/linear-create-issue.test.ts`

**Interfaces:**
- Consumes: nothing from earlier tasks.
- Produces: `linearCreateIssue(req: LinearCreateIssueRequest): Promise<LinearCreateIssueResult>` where request is `{ title, body, fingerprint }` and result is `{ ref, url, deduped }`. Reads `LINEAR_API_TOKEN` and `LINEAR_TEAM_KEY` from the environment.

- [ ] **Step 1: Confirm the two GraphQL shapes against the real API**

The engine's `LinearGraphqlClient` proves Linear's filter syntax — `issueLabels(filter: { team: { key: { eq: $teamKey } }, name: { eq: $name } })` — but it has **no create and no search**, so those two shapes are unverified here. Confirm both before implementing:

```bash
LINEAR_GQL() { curl -s -X POST https://api.linear.app/graphql \
  -H "Authorization: $LINEAR_API_TOKEN" -H 'Content-Type: application/json' \
  --data "$1"; }

# a) team id by key
LINEAR_GQL '{"query":"query($k:String!){teams(filter:{key:{eq:$k}}){nodes{id key name}}}","variables":{"k":"'"$LINEAR_TEAM_KEY"'"}}'

# b) does IssueFilter support a description substring match?
LINEAR_GQL '{"query":"query($q:String!){issues(filter:{description:{contains:$q}},first:1){nodes{id identifier}}}","variables":{"q":"agentops-fingerprint"}}'
```

(a) must return one node. If (b) returns an `errors` array, `IssueFilter.description` does not support `contains` on this API version — fall back to Linear's `searchIssues(term:)` and adjust Step 4's `findByFingerprint` query accordingly, keeping the same function signature and tests.

**Which team key to use is still an open decision (spec §2.1 item 4).** The activity takes it from `LINEAR_TEAM_KEY`, so this task is not blocked: implement against whatever team you test with, and the value is set in S3.

- [ ] **Step 2: Write the failing tests**

`agentops/activities/linear-create-issue.test.ts`:

```typescript
import { describe, expect, it, vi, beforeEach, afterEach } from 'vitest';
import { linearCreateIssue, FINGERPRINT_MARKER } from './linear-create-issue';

function gqlMock(responses: unknown[]) {
  const calls: string[] = [];
  const fn = vi.fn(async (_url: string, init: { body: string }) => {
    calls.push(init.body);
    return { ok: true, status: 200, json: async () => responses.shift() };
  });
  return { fn: fn as unknown as typeof fetch, calls };
}

const TEAM = { data: { teams: { nodes: [{ id: 'team-uuid' }] } } };

describe('linearCreateIssue', () => {
  beforeEach(() => {
    process.env.LINEAR_API_TOKEN = 'lin_test';
    process.env.LINEAR_TEAM_KEY = 'PROD';
  });
  afterEach(() => {
    delete process.env.LINEAR_API_TOKEN;
    delete process.env.LINEAR_TEAM_KEY;
    vi.restoreAllMocks();
  });

  it('throws when the token is missing', async () => {
    delete process.env.LINEAR_API_TOKEN;
    await expect(
      linearCreateIssue({ title: 't', body: 'b', fingerprint: 'f' }),
    ).rejects.toThrow(/LINEAR_API_TOKEN/);
  });

  it('throws when the team key is missing', async () => {
    delete process.env.LINEAR_TEAM_KEY;
    await expect(
      linearCreateIssue({ title: 't', body: 'b', fingerprint: 'f' }),
    ).rejects.toThrow(/LINEAR_TEAM_KEY/);
  });

  it('creates an issue and embeds the fingerprint marker in the description', async () => {
    const m = gqlMock([
      TEAM,
      { data: { issues: { nodes: [] } } },
      {
        data: {
          issueCreate: {
            success: true,
            issue: { id: 'i1', identifier: 'PROD-7', url: 'https://linear.app/x/PROD-7' },
          },
        },
      },
    ]);
    global.fetch = m.fn;

    const res = await linearCreateIssue({ title: 'boom', body: 'details', fingerprint: 'rollbar-item-102' });

    expect(res).toEqual({ ref: 'PROD-7', url: 'https://linear.app/x/PROD-7', deduped: false });
    const createCall = m.calls[2];
    expect(createCall).toContain(FINGERPRINT_MARKER);
    expect(createCall).toContain('rollbar-item-102');
    expect(createCall).toContain('team-uuid');
  });

  it('does NOT create a second issue for a fingerprint already present', async () => {
    const m = gqlMock([
      TEAM,
      { data: { issues: { nodes: [{ id: 'i1', identifier: 'PROD-7', url: 'https://linear.app/x/PROD-7' }] } } },
    ]);
    global.fetch = m.fn;

    const res = await linearCreateIssue({ title: 'boom', body: 'details', fingerprint: 'rollbar-item-102' });

    expect(res).toEqual({ ref: 'PROD-7', url: 'https://linear.app/x/PROD-7', deduped: true });
    // Two calls only: team lookup + search. No issueCreate.
    expect(m.calls).toHaveLength(2);
    expect(m.calls.join(' ')).not.toContain('issueCreate');
  });

  it('surfaces GraphQL errors instead of silently succeeding', async () => {
    const m = gqlMock([{ errors: [{ message: 'Authentication required' }] }]);
    global.fetch = m.fn;
    await expect(
      linearCreateIssue({ title: 't', body: 'b', fingerprint: 'f' }),
    ).rejects.toThrow(/Authentication required/);
  });
});
```

The dedupe test is the important one: `rollbarMonitor` polls every 60 seconds, so without dedupe a single recurring error becomes an unbounded stream of identical Linear issues within an hour.

- [ ] **Step 3: Run the tests to verify they fail**

```bash
cd workers/employee-hub
npm test -- agentops/activities/linear-create-issue.test.ts
```

Expected: FAIL — `FINGERPRINT_MARKER` is not exported and the stub returns `{ ref: '', url: '', deduped: true }`.

- [ ] **Step 4: Implement the activity**

```typescript
export interface LinearCreateIssueRequest {
  title: string;
  body: string;
  fingerprint: string;
}

export interface LinearCreateIssueResult {
  ref: string;
  url: string;
  deduped: boolean;
}

/**
 * Dedupe marker embedded in the issue description.
 *
 * The engine's createIssue does dedupe engine-side via dedupeFingerprint, but
 * that path is unavailable here: LinearTrackerPort.createIssue throws
 * 'not implemented', and employee-hub-monorepo has GitHub Issues disabled. So
 * this activity owns dedupe.
 *
 * The marker lives in the DESCRIPTION rather than the title on purpose: dedupe
 * correctness must not depend on nobody editing a title.
 */
export const FINGERPRINT_MARKER = 'agentops-fingerprint:';

const ENDPOINT = 'https://api.linear.app/graphql';

async function gql<T>(token: string, query: string, variables: Record<string, unknown>): Promise<T> {
  const res = await fetch(ENDPOINT, {
    method: 'POST',
    headers: { Authorization: token, 'Content-Type': 'application/json' },
    body: JSON.stringify({ query, variables }),
  });
  if (!res.ok) {
    throw new Error(`Linear GraphQL request failed: HTTP ${res.status}`);
  }
  const body = (await res.json()) as { data?: T; errors?: { message: string }[] };
  if (body.errors?.length) {
    throw new Error(`Linear GraphQL error: ${body.errors.map((e) => e.message).join('; ')}`);
  }
  if (!body.data) {
    throw new Error('Linear GraphQL returned no data');
  }
  return body.data;
}

function marker(fingerprint: string): string {
  return `<!-- ${FINGERPRINT_MARKER} ${fingerprint} -->`;
}

/**
 * Project-owned activity: holds the Linear API token, injected by the
 * project-worker chart's envFrom over the `linear-token` Secret. No engine
 * change and no engine release is involved — this is the payoff of hosting the
 * workflow Tier-2.
 */
export async function linearCreateIssue(
  req: LinearCreateIssueRequest,
): Promise<LinearCreateIssueResult> {
  const token = process.env.LINEAR_API_TOKEN;
  if (!token) {
    throw new Error('LINEAR_API_TOKEN is not set on the worker pod');
  }
  const teamKey = process.env.LINEAR_TEAM_KEY;
  if (!teamKey) {
    throw new Error('LINEAR_TEAM_KEY is not set on the worker pod');
  }

  const teams = await gql<{ teams: { nodes: { id: string }[] } }>(
    token,
    'query($k:String!){teams(filter:{key:{eq:$k}}){nodes{id}}}',
    { k: teamKey },
  );
  const teamId = teams.teams.nodes[0]?.id;
  if (!teamId) {
    throw new Error(`Linear team with key "${teamKey}" not found`);
  }

  const found = await gql<{
    issues: { nodes: { id: string; identifier: string; url: string }[] };
  }>(
    token,
    'query($q:String!){issues(filter:{description:{contains:$q}},first:1){nodes{id identifier url}}}',
    { q: marker(req.fingerprint) },
  );
  const existing = found.issues.nodes[0];
  if (existing) {
    return { ref: existing.identifier, url: existing.url, deduped: true };
  }

  const created = await gql<{
    issueCreate: {
      success: boolean;
      issue: { id: string; identifier: string; url: string } | null;
    };
  }>(
    token,
    'mutation($t:String!,$d:String!,$team:String!){issueCreate(input:{title:$t,description:$d,teamId:$team}){success issue{id identifier url}}}',
    {
      t: req.title,
      d: `${req.body}\n\n${marker(req.fingerprint)}`,
      team: teamId,
    },
  );
  if (!created.issueCreate.success || !created.issueCreate.issue) {
    throw new Error('Linear issueCreate did not succeed');
  }
  const issue = created.issueCreate.issue;
  return { ref: issue.identifier, url: issue.url, deduped: false };
}
```

- [ ] **Step 5: Run the tests to verify they pass**

```bash
npm test -- agentops/activities/linear-create-issue.test.ts
npm run typecheck
```

Expected: 5 passed, typecheck clean.

- [ ] **Step 6: Commit**

```bash
cd ../..
git add workers/employee-hub
git commit -m "feat(worker): Linear issue creation with fingerprint dedupe

Dedupe lives here, not engine-side: LinearTrackerPort.createIssue throws
'not implemented' and employee-hub-monorepo has GitHub Issues disabled, so
engineActivities().createIssue is unusable for this project. A project-owned
activity holding the Linear token needs no engine change at all.

The fingerprint marker goes in the DESCRIPTION, not the title — dedupe
correctness must not depend on nobody editing a title. Without dedupe a
60-second poll loop turns one recurring error into an unbounded stream of
identical issues, so that is the test that matters most."
```

---

## Task 8: The `rollbarMonitor` workflow

**Files:**
- Modify: `workers/employee-hub/agentops/workflows/rollbar-monitor.ts`
- Create: `workers/employee-hub/agentops/workflows/rollbar-monitor.test.ts`

**Interfaces:**
- Consumes: `rollbarFetch` (Task 6) and `linearCreateIssue` (Task 7) by activity name; `childDevCycle` from `@agentic-ops/engine-sdk/workflow`.
- Produces: `rollbarMonitor(input: RollbarMonitorInput, carry?: RollbarMonitorCarry): Promise<{ filed: number }>`, registered by `worker.ts` (already wired in Task 5).

- [ ] **Step 1: Write the failing tests**

`agentops/workflows/rollbar-monitor.test.ts`:

```typescript
import { describe, expect, it } from 'vitest';
import { TestWorkflowEnvironment } from '@temporalio/testing';
import { Worker } from '@temporalio/worker';
import { rollbarMonitor, type RollbarItem } from './rollbar-monitor';

const item = (id: string): RollbarItem => ({
  id,
  title: `error ${id}`,
  body: 'details',
  fingerprint: `rollbar-item-${id}`,
});

describe('rollbarMonitor', () => {
  it('files each injected finding exactly once and counts only new issues', async () => {
    const env = await TestWorkflowEnvironment.createTimeSkipping();
    try {
      const seen: string[] = [];
      const worker = await Worker.create({
        connection: env.nativeConnection,
        taskQueue: 'test',
        workflowsPath: require.resolve('./rollbar-monitor'),
        activities: {
          rollbarFetch: async (cursor: string) => ({ items: [], nextCursor: cursor }),
          linearCreateIssue: async (req: { fingerprint: string }) => {
            const deduped = seen.includes(req.fingerprint);
            if (!deduped) seen.push(req.fingerprint);
            return { ref: 'PROD-1', url: 'https://linear.app/x/PROD-1', deduped };
          },
        },
      });

      const result = await worker.runUntil(
        env.client.workflow.execute(rollbarMonitor, {
          taskQueue: 'test',
          workflowId: 'wf-files-once',
          args: [
            {
              repo: 'flair-hr/employee-hub-monorepo',
              project: 'employee-hub-monorepo',
              findings: [item('1'), item('2'), item('1')],
              maxPolls: 1,
            },
          ],
        }),
      );

      expect(result.filed).toBe(2);
      expect(seen).toEqual(['rollbar-item-1', 'rollbar-item-2']);
    } finally {
      await env.teardown();
    }
  });

  it('does not call childDevCycle when autoFix is false', async () => {
    const env = await TestWorkflowEnvironment.createTimeSkipping();
    try {
      const worker = await Worker.create({
        connection: env.nativeConnection,
        taskQueue: 'test',
        workflowsPath: require.resolve('./rollbar-monitor'),
        activities: {
          rollbarFetch: async (cursor: string) => ({ items: [], nextCursor: cursor }),
          linearCreateIssue: async () => ({ ref: 'PROD-1', url: 'u', deduped: false }),
        },
      });

      const result = await worker.runUntil(
        env.client.workflow.execute(rollbarMonitor, {
          taskQueue: 'test',
          workflowId: 'wf-no-autofix',
          args: [
            {
              repo: 'flair-hr/employee-hub-monorepo',
              project: 'employee-hub-monorepo',
              autoFix: false,
              findings: [item('1')],
              maxPolls: 1,
            },
          ],
        }),
      );

      // A devCycle child would fail here: nothing polls ENGINE_QUEUE in this test.
      expect(result.filed).toBe(1);
    } finally {
      await env.teardown();
    }
  });

  it('advances the cursor from rollbarFetch across polls', async () => {
    const env = await TestWorkflowEnvironment.createTimeSkipping();
    try {
      const cursors: string[] = [];
      const worker = await Worker.create({
        connection: env.nativeConnection,
        taskQueue: 'test',
        workflowsPath: require.resolve('./rollbar-monitor'),
        activities: {
          rollbarFetch: async (cursor: string) => {
            cursors.push(cursor);
            return { items: [], nextCursor: String(cursors.length) };
          },
          linearCreateIssue: async () => ({ ref: 'PROD-1', url: 'u', deduped: false }),
        },
      });

      await worker.runUntil(
        env.client.workflow.execute(rollbarMonitor, {
          taskQueue: 'test',
          workflowId: 'wf-cursor',
          args: [
            {
              repo: 'flair-hr/employee-hub-monorepo',
              project: 'employee-hub-monorepo',
              maxPolls: 3,
            },
          ],
        }),
      );

      expect(cursors).toEqual(['', '1', '2']);
    } finally {
      await env.teardown();
    }
  });
});
```

Note `maxPolls` — a bounded-run input the reference lacks. Without it the workflow loops forever and no test can ever assert a return value. In production it is unset and the loop is bounded by `continueAsNew` instead.

- [ ] **Step 2: Add `@temporalio/testing` and run the tests to verify they fail**

```bash
cd workers/employee-hub
npm install --save-dev @temporalio/testing@^1.11.0
npm test -- agentops/workflows/rollbar-monitor.test.ts
```

Expected: FAIL — the no-op workflow returns `{ filed: 0 }` and never calls either activity.

- [ ] **Step 3: Implement the workflow**

```typescript
import { continueAsNew, proxyActivities, sleep, workflowInfo } from '@temporalio/workflow';
import { childDevCycle } from '@agentic-ops/engine-sdk/workflow';

export interface RollbarItem {
  id: string;
  title: string;
  body: string;
  fingerprint: string;
}

export interface RollbarMonitorInput {
  repo: string;
  project: string;
  autoFix?: boolean;
  /** Inject synthetic findings in tests without calling Rollbar. */
  findings?: RollbarItem[];
  /** Bound the poll loop. Unset in production, where continueAsNew bounds it. */
  maxPolls?: number;
}

export interface RollbarMonitorCarry {
  cursor: string;
  filed: number;
}

const projectActivities = proxyActivities<{
  rollbarFetch(cursor: string): Promise<{ items: RollbarItem[]; nextCursor: string }>;
  linearCreateIssue(req: {
    title: string;
    body: string;
    fingerprint: string;
  }): Promise<{ ref: string; url: string; deduped: boolean }>;
}>({
  startToCloseTimeout: '2 minutes',
});

const POLL_INTERVAL_MS = 60_000;
const CONTINUE_AS_NEW_AFTER = 100;

/**
 * Polls Rollbar for new production errors and files them as Linear issues.
 *
 * Deterministic by construction: no I/O, no Date.now(), no Math.random(), no
 * direct timers. Cursor state rides continueAsNew's carry argument rather than
 * living in a module variable, which would not survive a workflow replay.
 *
 * Issues go to Linear via a project-owned activity, NOT via
 * engineActivities().createIssue — that runs against the engine's GitHub tracker
 * and employee-hub-monorepo has Issues disabled, so every call would fail.
 */
export async function rollbarMonitor(
  input: RollbarMonitorInput,
  carry?: RollbarMonitorCarry,
): Promise<{ filed: number }> {
  let cursor = carry?.cursor ?? '';
  let filed = carry?.filed ?? 0;
  let polls = 0;

  while (true) {
    polls += 1;

    let batch: RollbarItem[];
    if (input.findings?.length) {
      batch = input.findings;
    } else {
      const fetched = await projectActivities.rollbarFetch(cursor);
      cursor = fetched.nextCursor;
      batch = fetched.items;
    }

    for (const item of batch) {
      const res = await projectActivities.linearCreateIssue({
        title: item.title,
        body: item.body,
        fingerprint: item.fingerprint,
      });
      // Only count genuinely new issues. The activity dedupes by fingerprint, so
      // a recurring error re-seen on a later poll returns deduped:true.
      if (!res.deduped) {
        filed += 1;
      }

      if (input.autoFix) {
        await childDevCycle({
          taskId: `${workflowInfo().workflowId}-fix-${item.id}`,
          project: input.project,
          repo: input.repo,
          goal: `Fix Rollbar item: ${item.title}`,
        });
      }
    }

    if (input.maxPolls && polls >= input.maxPolls) {
      return { filed };
    }
    if (polls >= CONTINUE_AS_NEW_AFTER) {
      await continueAsNew<typeof rollbarMonitor>(input, { cursor, filed });
    }

    await sleep(POLL_INTERVAL_MS);
  }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

```bash
npm test -- agentops/workflows/rollbar-monitor.test.ts
npm test
npm run typecheck
npm run build
```

Expected: all three workflow tests pass, the full suite passes, typecheck and build clean.

- [ ] **Step 5: Prove the determinism constraint holds**

```bash
grep -nE "Date\.now|Math\.random|setTimeout|setInterval|fetch\(|require\(|process\.env" \
  agentops/workflows/rollbar-monitor.ts
```

Expected: no output. Any hit is a determinism violation that will corrupt workflow history on replay — the workflow module must do no I/O and read no ambient state.

- [ ] **Step 6: Commit**

```bash
cd ../..
git add workers/employee-hub
git commit -m "feat(worker): implement the rollbarMonitor workflow

Adapted from the engine's reference (docs/project-worker/), with two changes:
eng.createIssue is replaced by the project-owned linearCreateIssue activity, and
filed counts only non-deduped results so a recurring error doesn't inflate it.

Adds maxPolls, which the reference lacks: without a bound the loop never
returns and no test can assert anything. Unset in production, where
continueAsNew bounds history instead.

Determinism is enforced by a grep in the test steps, not just by convention."
```

---

## Task 9: Image pipeline

**Files:**
- Create: `.github/workflows/worker-employee-hub.yaml`
- Modify (by CI): `clusters/ops/projects/employee-hub-monorepo/{worker.yaml,agentops.json}`

**Interfaces:**
- Consumes: `workers/employee-hub/` (Tasks 5–8).
- Produces: `ghcr.io/flair-hr/agentops-worker-employee-hub:<sha>`, and the same tag written into both consumer files.

- [ ] **Step 1: Write the workflow**

```yaml
name: worker-employee-hub

on:
  pull_request:
    paths: ['workers/employee-hub/**', '.github/workflows/worker-employee-hub.yaml']
  push:
    branches: [main]
    paths: ['workers/employee-hub/**', '.github/workflows/worker-employee-hub.yaml']

concurrency:
  group: worker-employee-hub-${{ github.ref }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}

jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: write
      packages: write
    defaults:
      run:
        working-directory: workers/employee-hub
    steps:
      - uses: actions/checkout@v4

      - uses: actions/setup-node@v4
        with:
          node-version: 22
          cache: npm
          cache-dependency-path: workers/employee-hub/package-lock.json

      - run: npm ci
      - run: npm run typecheck
      - run: npm test
      - run: npm run build

      - uses: docker/setup-buildx-action@v3

      - uses: docker/login-action@v3
        if: github.ref == 'refs/heads/main'
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}

      - uses: docker/build-push-action@v6
        with:
          context: workers/employee-hub
          file: workers/employee-hub/Dockerfile
          push: ${{ github.ref == 'refs/heads/main' }}
          tags: ghcr.io/flair-hr/agentops-worker-employee-hub:${{ github.sha }}

      # ArgoCD Image Updater is NOT used for this image. The project-workers
      # ApplicationSet re-templates the generated Application from the git file,
      # so a live-object write-back would be reverted. A git commit is the
      # mechanism that actually holds.
      #
      # Both files are written by this ONE step so they cannot drift: the
      # ApplicationSet reads worker.yaml, the engine's ConfigMap reads
      # agentops.json, and a mismatch deploys one tag while advertising another.
      - name: Write the image tag into both consumers
        if: github.ref == 'refs/heads/main'
        working-directory: .
        run: |
          set -euo pipefail
          IMAGE="ghcr.io/flair-hr/agentops-worker-employee-hub:${{ github.sha }}"
          DIR=clusters/ops/projects/employee-hub-monorepo
          python3 - "$IMAGE" "$DIR" <<'PY'
          import json, pathlib, re, sys
          image, d = sys.argv[1], pathlib.Path(sys.argv[2])

          w = d / "worker.yaml"
          text = w.read_text()
          text, n = re.subn(r"^image:.*$", f"image: {image}", text, count=1, flags=re.M)
          if n != 1:
              raise SystemExit("expected exactly one image: line in worker.yaml")
          w.write_text(text)

          c = d / "agentops.json"
          cfg = json.loads(c.read_text())
          cfg["worker"]["image"] = image
          c.write_text(json.dumps(cfg, indent=2) + "\n")
          PY
          ./scripts/validate-manifests.sh
          if git diff --quiet; then
            echo "image tag unchanged; nothing to commit"
            exit 0
          fi
          git config user.name "github-actions[bot]"
          git config user.email "41898282+github-actions[bot]@users.noreply.github.com"
          git add "$DIR/worker.yaml" "$DIR/agentops.json"
          git commit -m "chore(worker): bump employee-hub worker image to ${{ github.sha }}"
          git push origin HEAD:main
```

- [ ] **Step 2: Verify the workflow parses**

```bash
ruby -ryaml -e 'YAML.load_file(".github/workflows/worker-employee-hub.yaml"); puts "YAML OK"'
```

Expected: `YAML OK`.

- [ ] **Step 3: Dry-run the tag-rewrite logic locally**

Extract the same Python into a scratch run against a copy, so a bug is found now rather than in CI:

```bash
cp -r clusters/ops/projects/employee-hub-monorepo /tmp/eh-test
python3 - "ghcr.io/flair-hr/agentops-worker-employee-hub:deadbeef" /tmp/eh-test <<'PY'
import json, pathlib, re, sys
image, d = sys.argv[1], pathlib.Path(sys.argv[2])
w = d / "worker.yaml"
text = w.read_text()
text, n = re.subn(r"^image:.*$", f"image: {image}", text, count=1, flags=re.M)
if n != 1:
    raise SystemExit("expected exactly one image: line in worker.yaml")
w.write_text(text)
c = d / "agentops.json"
cfg = json.loads(c.read_text())
cfg["worker"]["image"] = image
c.write_text(json.dumps(cfg, indent=2) + "\n")
PY
grep -n "^image:" /tmp/eh-test/worker.yaml
python3 -c "import json;print(json.load(open('/tmp/eh-test/agentops.json'))['worker']['image'])"
```

Expected: both print `…:deadbeef` — identical strings. Then confirm the JSON is still valid and the comments in `worker.yaml` survived:

```bash
jq empty /tmp/eh-test/agentops.json && echo "json ok"
head -3 /tmp/eh-test/worker.yaml
rm -rf /tmp/eh-test
```

- [ ] **Step 4: Commit**

```bash
git add .github/workflows/worker-employee-hub.yaml
git commit -m "ci(worker): build the employee-hub worker image and pin it in git

Pushes to ghcr.io/flair-hr/ with GITHUB_TOKEN — no long-lived registry secret
for an in-org package. Writes the tag into worker.yaml AND agentops.json in one
step so the ApplicationSet and the engine's ConfigMap cannot disagree.

Deliberately not Image Updater: the ApplicationSet re-templates the generated
Application from the git file, so a live-object write-back would be reverted."
```

---

## Task 10: Static checks for agent specs and image agreement

**Files:**
- Modify: `scripts/validate-manifests.sh`

**Interfaces:**
- Consumes: the project files from Task 4 and the image refs from Task 9.
- Produces: two new checks that run in CI via `.github/workflows/lint.yaml` (already invokes this script).

- [ ] **Step 1: Write the failing case for the agent-spec check**

Temporarily break the workflow name to a built-in, which would silently route the agent to `ENGINE_QUEUE` where nothing has the code:

```bash
python3 -c "
import json,pathlib
p=pathlib.Path('clusters/ops/projects/employee-hub-monorepo/agentops.json')
c=json.loads(p.read_text()); c['agents'][0]['workflow']='devCycle'
p.write_text(json.dumps(c,indent=2)+'\n')"
./scripts/validate-manifests.sh | tail -2
```

Expected: `All manifest checks passed.` — the bug. Nothing static catches it today; the engine only warns at reconcile time via `workerWarnings`.

- [ ] **Step 2: Add the two checks**

Append to `scripts/validate-manifests.sh`, before the final `if [ "$fail" -eq 0 ]` block:

```bash
echo
echo "== check 6: agent specs are well-formed =="
# The engine warns about a custom workflow with no worker block at RECONCILE
# time (workerWarnings in @agentops/policies). This catches it at PR time,
# plus the cases that surface as a 02:00 reconciler error: an unknown builtin,
# a malformed cron, or duplicate agent names.
shopt -s nullglob
for cfg in clusters/ops/projects/*/agentops.json; do
  dir=$(dirname "$cfg")
  slug=$(basename "$dir")
  has_worker=false
  [ -f "$dir/worker.yaml" ] && has_worker=true
  if ! command -v jq >/dev/null 2>&1; then break; fi

  dupes=$(jq -r '[.agents[]?.name] | group_by(.) | map(select(length>1)) | flatten | unique | join(",")' "$cfg")
  if [ -n "$dupes" ]; then
    echo "ERROR: $cfg has duplicate agent name(s): $dupes" >&2
    fail=1
  fi

  while IFS=$'\t' read -r name workflow schedule; do
    [ -n "$name" ] || continue
    if ! printf '%s' "$name" | grep -qE '^[a-z0-9]([a-z0-9-]*[a-z0-9])?$'; then
      echo "ERROR: $cfg agent \"$name\" is not kebab-case DNS-safe" >&2
      fail=1
    fi
    case "$workflow" in
      devCycle|whiteboxBugHunt|platform)
        echo "OK: $slug agent \"$name\" uses builtin workflow \"$workflow\"" ;;
      *)
        if [ "$has_worker" = true ]; then
          echo "OK: $slug agent \"$name\" uses custom workflow \"$workflow\" (Tier-2 worker present)"
        else
          echo "ERROR: $cfg agent \"$name\" schedules custom workflow \"$workflow\" but $dir has no worker.yaml -- it would start on proj-$slug, a queue nothing polls" >&2
          fail=1
        fi ;;
    esac
    if [ "$schedule" != "continuous" ]; then
      fields=$(printf '%s' "$schedule" | awk '{print NF}')
      if [ "$fields" -ne 5 ]; then
        echo "ERROR: $cfg agent \"$name\" schedule \"$schedule\" is neither \"continuous\" nor a 5-field cron" >&2
        fail=1
      fi
    fi
  done < <(jq -r '.agents[]? | [.name, .workflow, .schedule] | @tsv' "$cfg")
done

echo
echo "== check 7: worker.yaml and agentops.json agree on the image =="
for worker in clusters/ops/projects/*/worker.yaml; do
  dir=$(dirname "$worker")
  slug=$(basename "$dir")
  cfg="$dir/agentops.json"
  [ -f "$cfg" ] || continue
  command -v jq >/dev/null 2>&1 || break
  w_img=$(grep -E '^image:' "$worker" | head -1 | sed 's/^image:[[:space:]]*//' | tr -d '"'"'")
  c_img=$(jq -r '.worker.image // ""' "$cfg")
  if [ "$w_img" = "$c_img" ]; then
    echo "OK: $slug image refs agree"
  else
    echo "ERROR: $slug image mismatch -- worker.yaml has \"$w_img\", agentops.json has \"$c_img\". The ApplicationSet reads one and the engine's ConfigMap the other, so they must be identical." >&2
    fail=1
  fi
done
```

- [ ] **Step 3: Run to verify the broken workflow name is caught**

```bash
./scripts/validate-manifests.sh 2>&1 | grep -E "check 6|ERROR"
```

Expected: an ERROR for agent `rollbar-monitor` — with `workflow: devCycle` it is a builtin, so it now reports `OK` for the builtin case but the *paused Tier-2 worker* is unused. Re-break it in the more dangerous direction instead:

```bash
git checkout clusters/ops/projects/employee-hub-monorepo/agentops.json
mv clusters/ops/projects/employee-hub-monorepo/worker.yaml /tmp/worker.yaml.bak
./scripts/validate-manifests.sh 2>&1 | grep -E "ERROR"
```

Expected: `ERROR: … schedules custom workflow "rollbarMonitor" but … has no worker.yaml -- it would start on proj-employee-hub-monorepo, a queue nothing polls`.

- [ ] **Step 4: Restore and verify green**

```bash
mv /tmp/worker.yaml.bak clusters/ops/projects/employee-hub-monorepo/worker.yaml
./scripts/validate-manifests.sh 2>&1 | tail -2
```

Expected: `All manifest checks passed.`

- [ ] **Step 5: Verify the image-agreement check catches drift**

```bash
sed -i '' 's|^image: .*|image: ghcr.io/flair-hr/agentops-worker-employee-hub:wrong|' \
  clusters/ops/projects/employee-hub-monorepo/worker.yaml
./scripts/validate-manifests.sh 2>&1 | grep -E "check 7|ERROR"
```

Expected: `ERROR: employee-hub-monorepo image mismatch`. Then restore:

```bash
git checkout clusters/ops/projects/employee-hub-monorepo/worker.yaml
./scripts/validate-manifests.sh 2>&1 | tail -2
```

Expected: `All manifest checks passed.`

- [ ] **Step 6: Commit**

```bash
git add scripts/validate-manifests.sh
git commit -m "feat(validate): agent-spec checks + worker image agreement

check 6 catches at PR time what the engine only warns about at reconcile time
(a custom workflow with no worker.yaml starts on a queue nothing polls), plus
unknown builtins, malformed crons and duplicate agent names.

check 7 asserts worker.yaml and agentops.json name the SAME image. The
ApplicationSet reads one and the engine's ConfigMap the other; drift deploys one
tag while advertising another. Both are written by one CI step, and this is what
proves it stayed that way."
```

---

## Task 11: Instance CLAUDE.md, docs, and PR #1

**Files:**
- Modify: `CLAUDE.md`
- Modify: `docs/PROJECTS.md`
- Create: the pull request

**Interfaces:**
- Consumes: everything above.

- [ ] **Step 1: Rewrite `CLAUDE.md` for the instance**

Replace the whole file:

```markdown
# Agent rules — agentops-platform-flairhr (GitOps / ArgoCD)

flair.hr's Agentic Ops instance, instantiated from the `agentops-platform` template.
The `root` Application (`bootstrap/root-app.yaml`) renders every child Application
under `clusters/ops/`. ArgoCD syncs from `origin/main`, so a broken manifest merged
to `main` breaks the live cluster even if the branch you tested from looked fine.

## Git repo references MUST use the HTTPS URL

Every ArgoCD `Application` (and the `root` app) must reference this repo as:

```yaml
repoURL: https://github.com/flair-hr/agentops-platform-flairhr.git
```

Using `git@github.com:flair-hr/agentops-platform-flairhr.git` makes ArgoCD fail with
`authentication required: Repository not found` — the app shows `Sync: Unknown` and
silently stops reconciling (health may still read "Healthy" vacuously).

```bash
grep -rn "repoURL" --include="*.yaml" clusters/ bootstrap/ | grep -v 'https://github.com/flair-hr'
# ^ must return only the oci://ghcr.io chart sources, which are registry-based
```

## This repo contains CODE, unlike the template

`workers/employee-hub/` is a TypeScript package that builds a container image. That
is a **deliberate divergence** from the template's "config is the state" rule, taken
so that `flair-hr/employee-hub-monorepo` stays completely untouched — no product-team
CI changes, no dependency additions, no reviews from that team.

Consequences: this repo has a Node toolchain and a lockfile, and a CI failure here can
be a *build* failure rather than only a manifest lint failure. Do not generalise the
divergence — new platform config still belongs in `clusters/`, not in code.

## Nothing bumps the chart targetRevision

ArgoCD Image Updater updates engine **image tags** only (commit-free `argocd`
write-back). It does **not** touch the chart `targetRevision` in
`clusters/ops/engine/application.yaml`, and neither does engine CI.

**Any engine change touching `charts/engine/**` or `charts/project-worker/**` requires
a manual `targetRevision` bump to the merge sha.** Skipping it runs new image code
against an old chart — the failure mode that crash-looped the homelab worker with
`ENOENT /etc/managed-projects` when a ConfigMap-reading image landed on a chart with
no volume mount and no `secrets:get` RBAC. A code-only engine change needs no bump.

Corollary: the engine image version is **not** git-recorded under commit-free
write-back, so engine rollback is imperative (pin a sha in the live Application's Helm
params), not `git revert`.

## The employee-hub worker image IS git-recorded

Unlike the engine images, `workers/employee-hub`'s tag is written into
`clusters/ops/projects/employee-hub-monorepo/worker.yaml` **and** its `agentops.json`
by `.github/workflows/worker-employee-hub.yaml`. Image Updater is deliberately not
used for it: the `project-workers` ApplicationSet re-templates the generated
Application from the git file and would revert a live-object write-back.

Both files must always name the same image — `./scripts/validate-manifests.sh`
check 7 enforces it.

## Working conventions

- ArgoCD watches `main`. After merging, verify with `kubectl get applications -n argocd`
  that new/changed apps are `Synced / Healthy` — don't assume merge == deployed.
- Cut fix branches from `origin/main`, not from stale local branches.
- `./scripts/validate-manifests.sh` must pass before committing anything under
  `clusters/`.
- Secrets are SOPS/age-encrypted, always. `.sops.yaml` currently carries the
  `__FLAIR_AGE_RECIPIENT__` placeholder — no `*.enc.yaml` can be created until a real
  age key replaces it.
```

- [ ] **Step 2: Update `docs/PROJECTS.md` for the instance's actual projects**

Replace the "Onboarding" section's reference to `clusters/ops/projects/example/` (deleted in Task 4) with:

```markdown
## The projects in this instance

| Project | Repo | Tier | Agents |
|---|---|---|---|
| `employee-hub-monorepo` | `flair-hr/employee-hub-monorepo` | 2 — `workers/employee-hub/` | `rollbar-monitor` (continuous, currently `enabled: false`) |
| `salesforce-package` | `flair-hr/salesforce-package` | 1 | none yet |

There is no `example/` placeholder — copy `employee-hub-monorepo/` (Tier-2) or
`salesforce-package/` (Tier-1, wiring only) instead, and remember to append the new
project's keys to `clusters/ops/projects/kustomization.yaml`.

`salesforce-package` deliberately carries no `agentops.json`: with no agents and no
config overrides there is nothing to put in one, and omitting it makes the engine fall
back to reading `agentops.json` from the target repo — which that repo does not carry,
so the project resolves with defaults and schedules nothing.
```

- [ ] **Step 3: Full verification sweep**

```bash
./scripts/validate-manifests.sh | tail -2
grep -rn "repoURL" --include="*.yaml" clusters/ bootstrap/ | grep -v 'https://github.com/flair-hr' | grep -v 'oci://'
grep -rn "est1908" clusters/ bootstrap/ scripts/ .sops.yaml | grep -v flairhr.est1908.top | grep -v ghcr.io/est1908-agentic-ops
kubectl kustomize clusters/ops > /dev/null && echo "kustomize render OK"
(cd workers/employee-hub && npm ci && npm run typecheck && npm test && npm run build)
```

Expected: validation passes; both greps print nothing; kustomize renders; the worker package's typecheck, tests and build all pass.

`kubectl kustomize` may fail on the KSOPS secret generators without an age key. If it does, confirm the failure names only `secret-generator.yaml` / SOPS and no dangling reference to a component deleted in Task 3 — that is the specific thing this render is checking for.

- [ ] **Step 4: Commit and open PR #1**

```bash
git add -A
git commit -m "docs: instance CLAUDE.md and PROJECTS.md

Records the two divergences an agent must know before editing: this repo
contains code (workers/employee-hub) unlike the template, and nothing bumps the
chart targetRevision — a charts/** change needs a manual bump or the cluster
runs new image code against an old chart."
git push -u origin feat/flairhr-instance
gh pr create --base main --head feat/flairhr-instance \
  --title "feat: flair.hr AgentOps instance — both projects + Tier-2 rollbarMonitor worker" \
  --body "Implements \`docs/superpowers/specs/2026-07-28-agentops-flairhr-instance-design.md\`.

Instantiated from \`agentops-platform\`, scrubbed, both flair repos onboarded, and a Tier-2 \`rollbarMonitor\` worker whose source lives here rather than in the product repo.

## Not a running system

This PR is authoring work. Cluster bring-up is a separate spec (S3) and needs: a host, a real age key (\`.sops.yaml\` carries \`__FLAIR_AGE_RECIPIENT__\`), the machine-user PAT, a Rollbar read token, a Linear API token, and \`LINEAR_TEAM_KEY\`.

## Highlights

- **\`enabled: false\`** on the \`rollbar-monitor\` agent — the image does not exist until this merges and CI builds it. A disabled spec creates a *paused* Temporal schedule, not none, so it is visible and resumable without a config change.
- **Linear output via a project-owned activity.** \`engineActivities().createIssue\` is unusable here: it runs against the engine's GitHub tracker and \`employee-hub-monorepo\` has Issues disabled. \`LinearTrackerPort.createIssue\` throws \`not implemented\`. A project-owned activity holding the Linear token needs no engine change at all.
- **Dedupe is the load-bearing test.** The workflow polls every 60s, so without it one recurring error becomes an unbounded stream of identical issues. The fingerprint marker lives in the issue *description*, not the title, so correctness doesn't depend on nobody editing a title.
- **Two new validate checks.** Agent specs (custom workflow with no worker.yaml, unknown builtins, bad crons, duplicate names) and worker-image agreement between \`worker.yaml\` and \`agentops.json\`.
- **This repo now contains code** — a deliberate divergence from the template's \"config is the state\" rule, taken so the product repo stays untouched. Recorded in \`CLAUDE.md\`.

## Still open

\`LINEAR_TEAM_KEY\` is unset — the activity reads it from the environment rather than hardcoding a guess, so this is an S3 value, not a blocker here."
```

---

## Deferred, with reasons

Not gaps — spec decisions recorded so a reviewer doesn't re-litigate them:

- **Whitebox bug hunting** on both repos (§10.1). Blocked on a working `createIssue` path per repo. The salesforce five-slice rotation analysis, the Anthropic tier pinning, and the label state are all preserved in the spec.
- **`LinearTrackerPort.createIssue`** (§10.2). Engine PR #170 added Linear *project resolution* to the git-owned path; issue *creation* is still unimplemented. Task 7 routes around it.
- **Tier-2 worker for `salesforce-package`.** No agents yet.
- **A sharding bughunt workflow** for real salesforce coverage.
- **GitHub App auth.** `kube-token-resolver.ts` reads a static `GITHUB_TOKEN`; App auth needs JWT → installation-token minting that does not exist.
