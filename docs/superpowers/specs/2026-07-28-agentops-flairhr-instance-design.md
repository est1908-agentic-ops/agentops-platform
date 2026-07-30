# Agentic Ops for flair.hr — instance design

**Date:** 2026-07-28
**Status:** design in review
**Scope:** author the `flair-hr/agentops-platform-flairhr` GitOps repo, onboard both
flair repos as managed projects, and scaffold a **Tier-2 custom workflow** for
`employee-hub-monorepo` whose code is hosted in the platform repo. Cluster bring-up and
bug hunting are separate, later specs.

> **This document's home.** Committed to `agentops-platform` (the template) because it is
> the only repo that existed when it was written. Implementation Task 1 copies it into the
> new repo's `docs/superpowers/specs/` and `git rm`s it from the template — flair-specific
> content does not belong in a repo intended to go public as a distributable template.

## 1. Goal

Give flair.hr a self-hosted Agentic Ops instance. Its **first workload is
`rollbarMonitor` on `flair-hr/employee-hub-monorepo`** — a Tier-2 custom Temporal workflow
that polls Rollbar for new production errors and files them as Linear issues, running in a
project worker whose source lives in this platform repo rather than in the product repo.

`flair-hr/salesforce-package` is onboarded as a managed project in the same PR but carries
no agents yet.

**Whitebox bug hunting is deferred** (§10). It was the original first workload; two
findings during design moved it out of scope, and both are recorded so they are not
rediscovered.

Scope covers the platform wiring, the worker package, the workflow and its two activities,
the image pipeline, and the deploy path. The workflow is adapted from the engine's
reference implementation rather than written from scratch (§8.2); the substantive new code
is the Linear output activity and its dedupe (§9.1).

## 2. Decomposition

| | Spec | Repo | Status |
|---|---|---|---|
| **S1** | Publish engine `engine` + `project-worker` charts and images to a public registry | `agentops-engine` | Prerequisite for deploy, not for authoring |
| **S2** | Author the flair instance: scrub, both projects, Tier-2 scaffold | `agentops-platform-flairhr` | **This spec** |
| **S3** | Cluster bring-up + first worker run | `agentops-platform-flairhr` | Needs a host, age key, PAT, model credentials |
| **S4** | Whitebox bug hunting on both repos | both | Deferred — see §10 |

S2's deliverable is a repo that passes `./scripts/validate-manifests.sh`, renders under
`kubectl kustomize clusters/ops`, builds its worker image in CI, and is reviewable as one
PR diff. It is not a running system.

### 2.1 Blockers carried into S3

1. **The engine's Helm charts are OCI artifacts in the same registry as its images**
   (`oci://…/engine`, `oci://…/project-worker`). The flair cluster cannot render either
   the `engine` Application or any `project-worker` Application without registry access.
   S1 must publish **both** charts, not only the engine one — the Tier-2 scaffold depends
   on `project-worker`.
2. **`.sops.yaml`'s age recipient is a placeholder** until S3 (§4). No `*.enc.yaml` can be
   created before then.
3. **No real secrets exist in the repo.** All S3 operator steps: the machine-user PAT
   (`github-token`), a Rollbar read token (`rollbar-token` → `ROLLBAR_ACCESS_TOKEN`), a
   Linear API token (`linear-token`), model credentials, Grafana admin and the Postgres
   password. The two project-owned tokens are what `rollbarMonitor` cannot run without.
4. **A Linear team must be chosen** for `linearCreateIssue` to file into. The workspace has
   eight teams (`Mobile`, `DX`, `Customer Happiness`, `Feature Request`, `Product`,
   `Website`, `Internal Salesforce`, `GTM`); `Product` is the likely target for hub
   errors, but this is the operator's call and the activity takes it as configuration, not
   a hardcoded value.

## 3. Repo creation

The repo **already exists**: `flair-hr/agentops-platform-flairhr`, private, default
branch `main`, size 0 (empty), created 2026-07-28T06:37:19Z. The operator's
`artem-kireev-flair` GitHub account holds `admin` on it.

A correction to an earlier assumption recorded here so the plan does not repeat it:
`CLAUDE.md`'s "no `gh` CLI / GitHub token" note describes the **bootstrap host**, not the
development machine. `gh` 2.87.3 is installed locally with three authenticated accounts,
and `artem-kireev-flair` has `push` on both target repos. Pushing the snapshot and
opening PR #1 are therefore in-scope automated steps, not operator steps.

Sequence:

1. `main` receives one commit: the verbatim template snapshot at
   `agentops-platform@67e0e6a`, message
   `chore: instantiate from agentops-platform @ 67e0e6a`.
2. All flair-specific work lands on `feat/flairhr-instance` and merges as PR #1, so the
   whole instantiation is one reviewable diff against a known-good baseline.

Not a fork of `agentops-platform`: a company org should not carry a fork relationship to
a personal private repo, and forks invite accidental cross-org PRs.

`git@github.com:flair-hr/agentops-platform-flairhr.git` is correct for the local git
remote. It must **never** appear as an ArgoCD `repoURL` (§4).

## 4. Identity scrub

48 `est1908` references exist across `clusters/`, `bootstrap/`, `scripts/`, `.sops.yaml`
and `.github/`.

| What | From | To |
|---|---|---|
| `repoURL` — every Application + `bootstrap/root-app.yaml` | `est1908-agentic-ops/agentops-platform.git` | `https://github.com/flair-hr/agentops-platform-flairhr.git` |
| Engine images + `oci://` chart repoURLs + Image Updater registry | `gitactions.est1908.top/agentic-ops` | `ghcr.io/est1908-agentic-ops` (public, per S1) |
| Public base host | `agentic-ops.est1908.top` | `agentops.flair.hr` **and** `agentic-ops.flairhr.est1908.top` (§6) |
| Internal `*.lab` hosts | temporal/grafana/mailpit ingresses | removed with their components (§5) |
| `.sops.yaml` age recipient | operator's personal age key | `__FLAIR_AGE_RECIPIENT__` placeholder; path rules unchanged |
| `secrets/**` | real SOPS-encrypted values | `*.example.yaml` shapes only |
| `scripts/validate-manifests.sh` check 1 | hardcoded `est1908-agentic-ops` | `flair-hr` |

**`repoURL` must be the HTTPS form.** Per `CLAUDE.md`, the `git@github.com:` form makes
ArgoCD fail with `authentication required: Repository not found`; the Application then
reads `Sync: Unknown` and silently stops reconciling while health may still report
Healthy.

**`validate-manifests.sh` check 1 is a trap if copied verbatim.** Line 29 greps for
`repoURL:\s*["']?git@github\.com:est1908-agentic-ops`. In the flair repo that pattern
never matches, so an SSH `git@github.com:flair-hr/...` repoURL passes CI — the exact
mistake the check exists to catch, now with false confidence attached. Re-point it to
`flair-hr`, or generalise to any `git@github\.com:`, which is slightly more robust.

**No real secrets in the repo.** The template ships
`secrets/engine/github-token.example.yaml` as a plaintext shape reference that is never
SOPS-encrypted, never referenced by a generator, and never applied. The flair repo
follows the same rule for every secret it will need, so `engine-secrets`'
`secret-generator.yaml` lists no real files at authoring time and check 2 passes
trivially.

## 5. Platform stack

**Kept:** `namespaces`, `postgres`, `postgres-exporter`, `temporal`, `alloy`, `loki`,
`tempo`, `prometheus`, `grafana`, `cert-manager`, `letsencrypt`, `argocd-image-updater`,
`engine`, `engine-secrets`, `managed-projects`, `projects`, `project-workers`.

**Dropped:** `technitium`, `step-ca`, `mailpit`, and `clusters/ops/projects/example/`.
Each removal deletes the directory, its `clusters/ops/kustomization.yaml` entry, and any
ingress host referencing it. Technitium and step-ca serve the `*.lab` internal zone on a
single node; this instance uses real public DNS and Let's Encrypt. MailPit is an SMTP
sink with no consumer here. `example/`'s two `configMapGenerator` entries go with its
directory, or check 5 fails.

`project-workers` is now load-bearing rather than inert: `employee-hub-monorepo` ships a
`worker.yaml` (§7), so the ApplicationSet's git-files generator emits a real
`project-worker-employee-hub-monorepo` Application.

Observability is kept deliberately: the engine exports OTel spans to Alloy
(`otelExporterOtlpEndpoint`), and the project worker chart takes its own `otel.endpoint`
— a custom workflow's orchestration spans are the main tool for debugging it.

### 5.1 ArgoCD Image Updater

Kept, at the operator's explicit direction, re-pointed at the public registry in three
places: `argocd-image-updater/values.yaml` (`prefix`, `api_url`), the four `image-list`
annotation entries on `engine/application.yaml`, and `engine/values.yaml`'s
`image.repository`.

**It covers the engine images only, not the flair worker image.** The project worker's
tag lives in `clusters/ops/projects/employee-hub-monorepo/worker.yaml`, which the
ApplicationSet reads as a git file; Image Updater writes to a live Application's Helm
parameters, which the ApplicationSet would re-template over. Those two mechanisms
conflict, so the worker tag is bumped by the platform repo's own CI instead (§8.3).

**Registry credentials may become dead configuration.** The current value is
`credentials: pullsecret:dev-agents/registry-credentials`, and a `credentials:` line
pointing at a Secret that does not exist breaks the updater. Against a public registry
there may be no pull secret at all. Whether GHCR permits the anonymous Bearer-token flow
for public packages is an **S3 verification item**; if credentials are dropped,
`argocd-image-updater/registry-rbac.yaml` (the Role granting `get` on
`registry-credentials` in `dev-agents`) is dead too and goes with it. S2 authors the line
as-is with a comment marking it S3-conditional.

**Engine rollback becomes imperative, not `git revert`.** Under commit-free `argocd`
write-back the deployed image sha lives in the live Application's Helm parameters, not in
git. Rolling back means pinning a sha there — a deliberate trade for unattended updates.

**Image Updater never bumps the chart `targetRevision`.** Any engine change touching
`charts/engine/**` requires a manual `targetRevision` bump in
`clusters/ops/engine/application.yaml` to the merge sha, or the cluster runs new image
code against an old chart. This exact failure crash-looped the homelab worker with
`ENOENT /etc/managed-projects` when the ConfigMap-reading image landed on a chart with no
volume mount and no `secrets:get` RBAC. A code-only engine change needs no bump. **This
rule goes into the flair repo's `CLAUDE.md`**, not only this spec — it is an operational
rule an agent must read before touching engine pins.

`bootstrap/root-app.yaml` already carries the required `ignoreDifferences` patch on
`/spec/sources/0/helm/parameters`; without it root's `selfHeal` reverts the write-back
within seconds. Because a fresh bootstrap applies root from git, this instance gets it
right from the first apply and needs no live-object retrofit.

## 6. DNS and TLS

One primary host plus one operator-controlled alias, so the platform is reachable before
flair IT delegates DNS.

| Component | Primary | Alias | Both? |
|---|---|---|---|
| Gateway | `agentops.flair.hr` | `agentic-ops.flairhr.est1908.top` | **alias only** |
| Console | `console.agentops.flair.hr` | `console.agentic-ops.flairhr.est1908.top` | **alias only** |
| Temporal UI | `temporal.agentops.flair.hr` | `temporal.agentic-ops.flairhr.est1908.top` | both |
| Grafana | `grafana.agentops.flair.hr` | `grafana.agentic-ops.flairhr.est1908.top` | both |

**The engine chart takes one host per ingress, so gateway and console get the alias
only.** `charts/engine/templates/gateway-ingress.yaml` reads a single
`.Values.gateway.ingress.host` and hardcodes `secretName: {{ .Release.Name }}-gateway-tls`;
`control-ingress.yaml` is the same shape. No `extraHosts`, no list-valued `tls`. Setting
values the chart does not read would render nothing and fail silently.

This costs little today: `agentops.flair.hr` has no A records yet, so it could not obtain
a certificate regardless. Serving gateway and console on both hosts requires teaching the
engine chart to accept a host list — a follow-up in `agentops-engine`, not a blocker here.
Grafana and Temporal are upstream charts that already accept host lists, so they carry
both.

`temporalUiBaseUrl` in `clusters/ops/engine/values.yaml` points at the **alias** host,
the one resolving on day one.

**Where both hosts are served, use one Certificate per host — never one spanning both.**
With both names on a single `tls` entry, Let's Encrypt HTTP-01 must satisfy every name on
the certificate, so while `agentops.flair.hr` has no A record the whole issuance fails and
the working alias loses TLS too. Separate `tls` entries with separate secret names isolate
the failure. This applies to Grafana and Temporal; gateway and console are single-host per
the note above, which sidesteps the problem entirely.

flair IT dependency: four A records under `agentops.flair.hr` (or a wildcard
`*.agentops.flair.hr` plus the apex) pointing at the ingress IP. The alias records are
the operator's.

## 7. Managed projects

```
clusters/ops/projects/employee-hub-monorepo/{project.yaml, agentops.json, worker.yaml}
clusters/ops/projects/salesforce-package/{project.yaml}
```

| Field | employee-hub-monorepo | salesforce-package |
|---|---|---|
| `project` | `employee-hub-monorepo` | `salesforce-package` |
| `repo` | `flair-hr/employee-hub-monorepo` | `flair-hr/salesforce-package` |
| `tokenSecret` | `github-token` | `github-token` |
| Tier | **2** — has `worker.yaml` | 1 — no worker, no agents yet |
| Default branch | `master` | `dev` |

Registered in `clusters/ops/projects/kustomization.yaml`: three `configMapGenerator`
entries (`employee-hub-monorepo__project.yaml`,
`employee-hub-monorepo__agentops.json`, `salesforce-package__project.yaml`), with
`example/`'s two removed. `worker.yaml` is deliberately **not** registered — the engine
never reads it; the `project-workers` ApplicationSet reads it directly. Kustomize cannot
glob a directory, so this registration is mandatory and check 5 enforces it.

`salesforce-package` gets no `agentops.json` at all in this round. With no agents and no
config overrides there is nothing to put in it, and omitting it means the engine falls
back to reading `agentops.json` from the target repo — which that repo does not carry, so
the project resolves with defaults and schedules nothing. That is the intended state
until S4.

### 7.1 employee-hub-monorepo `agentops.json`

The workflow is **`rollbarMonitor`** — the engine's reference Tier-2 workflow, and an apt
fit: `rollbar@^2.26.2` is already wired into both `packages/server` and `packages/web` of
the hub repo (`provideRollbarErrorReportingPlugin.ts`, `errorReporting/`, a `Rollbar.tsx`
context, `ErrorBoundary`), so production errors already flow to Rollbar.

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

`schedule: "continuous"` rather than a cron: the workflow is a long-running poll loop with
a durable cursor and `continueAsNew` after 100 polls to bound Temporal history. The
reconciler treats continuous agents separately — `reconcile-agents.ts:138` starts only
those that are `continuous && enabled`.

`repo` and `project` are passed explicitly in `input`. The reconciler injects `repo` only
for built-in workflows (`BUILTIN_WORKFLOW_INPUTS`); custom-workflow input is an
unvalidated `Record<string, unknown>`, so anything the workflow needs must be stated.
`autoFix: false` keeps `childDevCycle` off — it would otherwise open agent-authored PRs
against the hub repo for every Rollbar item.

Three deliberate choices:

- **`enabled: false`.** The workflow body does not exist yet. A scaffold that schedules a
  stub is a scaffold that pages someone at 03:00. Flipping this to `true` is the
  operator's signal that the workflow is real. Precisely: the reconciler maps a disabled
  spec to `plan.toPause` (`reconcile-agents.ts:118`), so the Temporal schedule is
  **created in a paused state** rather than not created — visible in the Temporal UI,
  resumable without a config change, and it will not fire.
- **`rollbarMonitor` must stay outside `BUILTIN_WORKFLOWS`** (`devCycle`,
  `whiteboxBugHunt`, `platform`) or `resolveAgentQueue` routes it to `ENGINE_QUEUE`, where
  nothing has the code. The agent `name` must stay kebab-case DNS-safe.
- **Two `externalSecrets`,** both project-owned and both mounted only on the project
  worker pod: `rollbar-token` (`ROLLBAR_ACCESS_TOKEN`, read scope, for the poll activity)
  and `linear-token` (for issue creation, §9). Mirrored as `externalSecretRefs` in
  `worker.yaml`.

`taskQueue` is omitted everywhere: `resolveAgentQueue` defaults a non-builtin workflow to
`proj-employee-hub-monorepo`, which is the same queue the `project-worker` chart makes
the pod poll. Setting it by hand in one place and not the other is the obvious way to get
a workflow that starts and never runs.

### 7.2 `worker.yaml`

```yaml
image: ghcr.io/flair-hr/agentops-worker-employee-hub:__IMAGE_TAG__
externalSecretRefs: ["rollbar-token", "linear-token"]
# taskQueue defaults to proj-employee-hub-monorepo; replicas to 1.
```

Mirrors the `agentops.json` `worker` block. The native config field is
`.worker.externalSecrets`; `worker.yaml` lifts it as `externalSecretRefs`. The
ApplicationSet keys the k8s-safe Application name off `path.basename` of the directory,
not the `project:` display value.

### 7.3 GitHub authentication

A **machine user with a classic PAT in one shared Secret.** A bot account (e.g.
`flair-agentops`) joins the `flair-hr` org with access to exactly these two repos; a
classic PAT with `repo` scope becomes the `github-token` Secret's `GITHUB_TOKEN` key;
both `project.yaml` files name it via `tokenSecret`.

Reasoning worth recording:

- **GitHub App auth is not supported.** `kube-token-resolver.ts` reads a static
  `GITHUB_TOKEN` key from the named Secret. App-based auth needs JWT → installation-token
  minting and refresh, which does not exist.
- **A machine user beats a personal PAT** on handover: not tied to the operator's account,
  does not grant the cluster everything the operator can see across `flair-hr`, and
  revocation is one click.
- **Per-project fine-grained PATs stay available** — the mechanism is already per-project
  by Secret name, so tightening is config, not code.

Creating the PAT is an S3 operator step. It must never appear in the repo or in an agent
transcript.

## 8. The Tier-2 scaffold

The engine ships a reference Tier-2 layout at `agentops-engine/docs/project-worker/`
(`worker.ts`, a workflow, a project-owned activity, `agentops.json`). Its README says to
copy it **into the project repo**. This design deliberately puts it in the **platform
repo** instead.

### 8.1 Why here, and what it costs

Hosting the worker in the platform repo leaves `employee-hub-monorepo` completely
untouched — no product-team CI changes, no dependency additions, no reviews from that
team. That is the whole benefit, and it is a real one.

The cost is a **documented departure from this repo's ground rules.** `README.md` states
"Config is the state" and that code lives in `agentops-engine` while this repo only pins
and deploys images. Adding a TypeScript package and an image build here breaks that
separation. The break is deliberate, is recorded in the flair repo's `CLAUDE.md`, and
does not propagate to the template.

Consequences to accept:

- The platform repo gains a Node toolchain, a lockfile, and a container build.
- A CI failure in the platform repo can now be a *build* failure, not only a manifest
  lint failure.
- The workflow's git history lives beside infrastructure history rather than beside the
  code it reasons about.

### 8.2 Layout

```
workers/employee-hub/
  package.json          # @agentic-ops/engine-sdk + @temporalio/{workflow,worker,common,client}
  tsconfig.json
  Dockerfile
  agentops/
    worker.ts                        # createEngineWorker — polls proj-employee-hub-monorepo
    workflows/
      rollbar-monitor.ts             # adapted from the engine reference; Linear output
    activities/
      rollbar-fetch.ts               # ROLLBAR_ACCESS_TOKEN — poll + cursor
      linear-create-issue.ts         # LINEAR_API_TOKEN — create + dedupe (§9)
```

`worker.ts` follows the reference exactly:

```ts
const worker = await createEngineWorker({
  connection,
  namespace: process.env.TEMPORAL_NAMESPACE,
  taskQueue: process.env.PROJECT_TASK_QUEUE ?? 'proj-employee-hub-monorepo',
  workflowsPath: require.resolve('./workflows/rollbar-monitor'),
  activities: {
    rollbarFetch: rollbarFetch.rollbarFetch,
    linearCreateIssue: linearCreateIssue.linearCreateIssue,
  },
});
```

`PROJECT_TASK_QUEUE` is set by the `project-worker` chart; the literal default is the
local-dev fallback and must match the chart's `proj-<slug>` default.

The workflow is adapted from `agentops-engine/docs/project-worker/agentops/workflows/rollbar-monitor.ts`
— that file is documentation, not a package, so it is copied and modified rather than
imported. Two changes from the reference:

- **`eng.createIssue` is replaced by the project-owned `linearCreateIssue` activity**
  (§9). The rest of the engine delegation (`engineActivities()`, and `childDevCycle()`
  behind `autoFix`) is unchanged.
- **The poll interval and `continueAsNew` threshold stay as the reference sets them**
  (60s, 100 polls) until real Rollbar volume says otherwise.

Determinism matters here in a way it does not for a stub: the workflow module must do no
I/O, and must not call `Date.now()`, `Math.random()` or timers directly — cursor state
rides through `continueAsNew`'s carry argument, and all I/O goes through the two
activities. The reference already obeys this; adaptations must not break it.

`@agentic-ops/engine-sdk` is **published publicly on npm** at 0.1.3, with entry points
`./workflow` and `./worker` and `zod` as its only dependency. No private registry, no
`.npmrc`, no auth is needed to install it — a dependency this design initially assumed
and verified otherwise.

### 8.3 Image pipeline

A workflow at `.github/workflows/worker-employee-hub.yaml`, triggered on pushes to `main`
that touch `workers/employee-hub/**`:

1. Build `workers/employee-hub/Dockerfile`.
2. Push to `ghcr.io/flair-hr/agentops-worker-employee-hub:<sha>` using `GITHUB_TOKEN`
   with `packages: write` — no long-lived registry credential needed for an in-org GHCR
   package.
3. Commit the new tag into both `clusters/ops/projects/employee-hub-monorepo/worker.yaml`
   and that project's `agentops.json` `worker.image`, so the two never drift.

Step 3 is why Image Updater is not used for this image (§5.1): the ApplicationSet
re-templates the generated Application from the git file, so a live-object write-back
would be reverted. A git commit is the mechanism that actually holds.

`__IMAGE_TAG__` is the authored placeholder. The first CI run replaces it; until then the
`project-worker` Application renders an unpullable image reference, which is correct and
visible rather than silently wrong. S3 sequences the first build before expecting a
healthy worker.

### 8.4 The security boundary this preserves

The `project-worker` chart mounts **only** Temporal connection config plus the
project's own `externalSecretRefs`. No engine credentials, no model tokens, no per-project
SCM token reach the worker pod. Privileged work is requested back through
`engineActivities()` / `engineAgent()` / `childDevCycle()`, which run on `ENGINE_QUEUE`
where those credentials live, and the engine stamps `project` into the workflow memo at
start to reject cross-repo calls.

Hosting the worker's *source* in the platform repo does not change this boundary — the
boundary is enforced by what the chart mounts, not by which repo the code came from.

## 9. Output path: Linear, via a project-owned activity

**Decision: `rollbarMonitor` files Linear issues from a project-owned
`linearCreateIssue` activity.** Two facts force it, and one makes it cheap.

**The reference body is blocked as written.** `rollbarMonitor`'s core action is
`eng.createIssue(...)`, which runs on the engine fleet against the engine's GitHub
`TrackerPort` — and `flair-hr/employee-hub-monorepo` has **GitHub Issues disabled**
(`has_issues: false`, checked 2026-07-28). Every poll cycle would fail on every item.

**The engine can route a project to Linear but cannot create Linear issues.** Since
engine PR #170 a project.yaml may declare `trackerType: linear` and the engine resolves it
(§10.2) — but `LinearTrackerPort.createIssue` still throws `'not implemented'` on
`origin/main`. Declaring the hub project Linear-tracked would therefore fail at exactly the
call `rollbarMonitor` depends on. Switching the engine's tracker is not an option without
engine work.

**But project-owned activities are exactly where project secrets live** — the reference's
own `rollbarFetch` reads `ROLLBAR_ACCESS_TOKEN` from the worker pod. An activity holding a
`linear-token` `externalSecret` calls Linear's GraphQL API directly. No engine change, no
engine release, no `FileManagedProjectStore` work. This is the payoff of hosting the
workflow Tier-2 rather than as a built-in.

### 9.1 Dedupe moves into the activity

`eng.createIssue`'s `dedupeFingerprint` parameter is **engine-side** dedupe. Dropping that
call means `linearCreateIssue` owns dedupe — and this is not optional bookkeeping: the
workflow polls every 60 seconds, so without dedupe a single recurring Rollbar error
becomes an unbounded stream of identical Linear issues within an hour.

`LinearClient` exposes `getIssue` / `createComment` / `findLabelId` / `setLabelIds` — **no
create and no search** — so the activity cannot reuse it and needs its own two GraphQL
calls: a fingerprint lookup and `issueCreate`. Two viable fingerprint stores:

- **A marker line in the issue description** (e.g. `<!-- agentops-fingerprint: <hash> -->`)
  found via Linear's `issueSearch`. Self-contained, survives label changes, and needs no
  Linear-side setup.
- **The Rollbar item's own `counter`/`fingerprint` in the title**, matched by prefix.
  Simpler to query but couples the issue title format to dedupe correctness.

The description-marker approach is recommended: dedupe correctness should not depend on
nobody editing a title.

Rollbar's own item grouping already collapses occurrences into one item with a stable
fingerprint, so the activity's job is only "have I filed *this item* before", not
clustering.

### 9.2 Alternatives, and why not

- **Enable GitHub Issues on the hub repo** — the reference then works verbatim, no Linear
  token, no dedupe code. Rejected because the operator chose Linear as the issue provider,
  and Issues being off on that repo is plausibly deliberate.
- **PR comments via `engineActivities()`** — no new secret and unaffected by the Issues
  setting, but a Rollbar error has no PR to comment on.
- **File to `salesforce-package`** (Issues enabled) — works today, wrong repo.

## 10. Deferred work

### 10.1 Whitebox bug hunting (S4)

`whiteboxBugHunt` was the intended first workload and is deferred at the operator's
direction. The design work already done is kept here so it is not repeated:

- **Both target repos need a working `createIssue` path**, which is what stalled it:
  `employee-hub-monorepo` has Issues disabled, and Linear has no engine-side create.
- **Model routing should be pinned to Anthropic** when it resumes. The global `bughunt`
  tier is `[claude/sonnet-5 high, pi/openrouter-deepseek-v4-pro]`, and entry order is
  also the session-limit fallback chain — so a session limit would silently re-send flair
  HR-SaaS source through OpenRouter to a third-party model. A project-local
  `tiers.bughunt` with a single Anthropic entry removes the fallback; a session limit then
  fails the run, which is the correct failure for company source. Project-local tiers win
  over global on name collision.
- **`salesforce-package` needs slicing.** It has 4,841 `.cls` files across 28 sfdx-source
  packages, and `flair-monolith/main/default` alone holds 1,252. A run is hard-capped at
  30 minutes of agent time (`timeoutMs: 1_800_000`) against a 200k-token brake, so one
  pass cannot see the repo. A five-slice weekday rotation (`flair-shared` /
  `flair-monolith/main/default` / other `flair-monolith` dirs / 2GDP feature packages /
  small packages + LWC + `permissionSets`) narrows the search space so the agent's
  prioritisation is meaningful — it does not achieve coverage, and `findingFingerprint`
  dedupe is what makes repetition accumulate findings instead of duplicating them.
  `flair-tests` (1,986 classes) is not worth a slice.
- **Focus prompts should cite each repo's own `AGENTS.md`** so findings land as violations
  of agreed rules. For `salesforce-package` that means Selector/Criteria discipline,
  `@AuraEnabled` misuse, `@InvocableMethod` surfaces declared `public` instead of `global`
  (invisible to subscriber-org Flows), missing `-meta.xml` at apiVersion 66, the 36-char
  class-name limit, plus SOQL/DML in loops, CRUD/FLS gaps, `without sharing` reachable via
  `@AuraEnabled`, hardcoded IDs and `SeeAllData=true` — and explicitly not duplicating
  `pmd-rulesets.xml`. For `employee-hub-monorepo`: tenant/authz scoping in resolvers and
  repositories, the documents API, PII in logs and GraphQL error extensions, TypeORM raw
  SQL, committed secrets — excluding codegen output, and reading `SECURITY-AUDIT.md`
  first to avoid re-filing accepted findings.
- **Label state**, checked 2026-07-28: neither repo has `agentops` or `whitebox`;
  `salesforce-package` has `bug`. Pre-create all three rather than relying on
  auto-creation at issue-creation time.
- **The trigger-label collision still applies.** `whiteboxBugHunt` files issues labelled
  `['agentops', 'bug', 'whitebox']`, and `agentops` is `DEFAULT_TRIGGER_LABEL` — the label
  the gateway uses to launch `devCycle`. The gateway is a webhook receiver, not a poller,
  so no webhook means no path from a labelled issue to a workflow start. Setting
  `gateway.triggerLabel: agentops-go` (a chart value) additionally ensures a future
  webhook install cannot retroactively arm an existing backlog into agent-authored PRs.

### 10.2 Linear tracker gaps

Recorded because they were discovered by reading the code and would otherwise be
rediscovered:

- `LinearTrackerPort.createIssue` throws `'not implemented'`.
- `LinearTrackerPort.removeLabel` throws `'not implemented'`.
- `LinearTrackerPort.label` is implemented but performs a non-atomic read-then-write
  (Linear's `issueUpdate` replaces the whole `labelIds` set). Its own comment says to
  revisit before anything wires it up for real.
- `LinearClient` exposes `getIssue` / `createComment` / `findLabelId` / `setLabelIds` —
  no create, no search. A dedupe-by-fingerprint path would need a search capability.
- **Linear project resolution exists** as of engine PR #170 (`origin/main` @ `4311285`,
  "reconnect Linear tracker integration against ConfigMap-backed registry"). A
  `project.yaml` may declare `trackerType: linear` with `linearTeamKey`,
  `linearTriggerLabelId` and `linearTokenSecret`; `FileManagedProjectStore` validates them
  and `resolveManagedProjectEntry` resolves the Linear token from the named K8s Secret. The
  gateway also gained a Linear issue-event route. So projects-as-GitOps' Linear gap is
  closed on the *resolution* side.

The remaining gap is issue **creation**, which is the half `rollbarMonitor` needs:
implement `LinearTrackerPort.createIssue` plus a search capability for
fingerprint dedupe. §9's project-owned-activity route avoids all of it, which is why the
decision there is unaffected by #170.

All engine findings in this spec were verified against `origin/main` @ `4311285`. An
earlier draft read them from a stale local branch and reported Linear resolution as absent;
that was wrong, and the `createIssue` gap — the one that actually blocks — was not.

### 10.3 Also out of scope

- **S1** — publishing engine charts and images publicly.
- **S3** — host, `bootstrap.sh`, real secrets, DNS records, first worker run.
- GitHub App authentication in the engine (§7.3).
- `devCycle`, `autoMerge`, or verify commands on either repo.
- A Tier-2 worker for `salesforce-package`.
- The remainder of template pivot step 3 on `agentops-platform` (`__TOKEN__`
  placeholders, `.template` sentinel, `check-customized.sh`, flipping the repo public).
  That this instance needed 48 manual substitutions is itself evidence for finishing that
  work.

## 11. Verification

S2 is authoring work, so verification is static plus a build.

1. `./scripts/validate-manifests.sh` — green. Covers the SSH-repoURL check (re-pointed per
   §4), KSOPS-referenced files existing, absence of the retired model gateway,
   `agentops.json` JSON validity, and project-field plus ConfigMap-coverage checks.
2. `grep -rn "repoURL" --include="*.yaml" clusters/ bootstrap/ | grep -v 'https://github.com'`
   — returns only `oci://` chart references, which are registry-based sources and are
   expected not to match.
3. `grep -rn "est1908" clusters/ bootstrap/ scripts/ .sops.yaml .github/` — returns only
   the intentional alias hostnames (§6) and the public registry organisation (§4).
4. `kubectl kustomize clusters/ops` — renders without error, catching dangling references
   to the dropped components (§5).
5. `workers/employee-hub` builds: install, typecheck, and a container build.
6. **The workflow is unit-testable without Rollbar or Linear.** `RollbarMonitorInput`
   carries a `findings?: RollbarItem[]` escape hatch precisely so tests inject synthetic
   items instead of calling Rollbar — the reference includes it and the adaptation keeps
   it. Tests must cover the dedupe path (§9.1): a repeated fingerprint files once.
   `@temporalio/testing` runs the workflow against mocked activities, which also enforces
   the determinism constraint in §8.2.
7. `worker.yaml`'s `image` and `agentops.json`'s `worker.image` are byte-identical. They
   are written by the same CI step (§8.3) and read by two different consumers; drift means
   the ApplicationSet deploys one tag while the engine's ConfigMap advertises another.

### 11.1 Checks to add

**Agent-spec validation**, extending `validate-manifests.sh` check 4 beyond `jq empty`:

- `workflow` is one of `BUILTIN_WORKFLOWS` (`devCycle`, `whiteboxBugHunt`, `platform`)
  **or** the project has a `worker.yaml` — a Tier-2 project may name its own workflow.
  The engine already covers this at runtime: `workerWarnings` (`reconcile-agents.ts:72`)
  emits a warning when a custom workflow is scheduled with no `worker` block, because it
  would start on `proj-<project>` where nothing polls. The value of duplicating it here is
  timing — a PR-time failure instead of a warning in worker logs after merge.
- `schedule` is `continuous` or a 5-field cron.
- Agent `name` values are unique within a file and kebab-case DNS-safe.

**Image-reference agreement** — assert verification item 7 in the same script, since it is
a two-file invariant no existing check covers.

Both run in CI via `.github/workflows/lint.yaml` and need only `jq`, which check 4
already requires and guards for.

## 12. References

- `docs/PROJECTS.md` — managed-project convention, `project.yaml` fields, the
  `managed-projects` ConfigMap, the shared `github-token` Secret.
- `.claude/skills/add-project/SKILL.md` — the onboarding procedure §7 follows.
- `agentops-engine/docs/project-worker/` — the reference Tier-2 layout §8 adapts.
- `agentops-engine/docs/authoring-project-workflows.md` — conceptual walkthrough for the
  workflow body the operator will write.
- `agentops-engine/docs/superpowers/specs/2026-07-12-project-worker-onboarding-design.md`
  — the `project-worker` chart, its values, and what it deliberately does not do.
- `agentops-engine/packages/contracts/src/{project-config,agents-manifest}.ts` — the
  `agentops.json` schema both project configs must satisfy.
- `agentops-engine/packages/policies/src/resolve-tier.ts` — `DEFAULT_TIERS` and
  project-local tier precedence.
- `docs/superpowers/specs/2026-07-24-projects-as-gitops-design.md` — why the project
  registry is git-owned.
- `docs/superpowers/specs/2026-07-15-agentops-platform-template-design.md` — the template
  pivot this instance is the first consumer of.
