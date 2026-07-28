# Agentic Ops for flair.hr — instance design

**Date:** 2026-07-28
**Status:** design approved, implementation pending
**Scope of this spec:** S2 only — authoring the `flair-hr/agentops-platform-flairhr`
GitOps repo, with `employee-hub-monorepo` and `salesforce-package` onboarded and
running daily whitebox bughunt. Cluster bring-up is a separate spec.

> **This document's home.** It is committed to `agentops-platform` (the template)
> because that is the only repo that exists today. Implementation Task 1 copies it
> into the new repo's `docs/superpowers/specs/` and `git rm`s it from the template —
> flair-specific content does not belong in a repo intended to go public as a
> distributable template.

## 1. Goal

Give flair.hr a self-hosted Agentic Ops instance whose **first and only workload is
whitebox bug hunting** on two repos:

- `flair-hr/employee-hub-monorepo`
- `flair-hr/salesforce-package`

Bughunt is the right first workflow because `whiteboxBugHunt` only clones, runs one
agent, and files deduplicated GitHub issues. It needs no CI integration, no verify
commands, no auto-merge, and no Tier-2 worker — and the `bughunt` tier already exists
in `DEFAULT_TIERS` (`agentops-engine/packages/policies/src/resolve-tier.ts`), so it
needs no tier seeding either. The blast radius is "issues get filed".

## 2. Decomposition

Three specs. Only S2 is in scope here.

| | Spec | Repo | Status |
|---|---|---|---|
| **S1** | Publish engine charts + images to a public registry | `agentops-engine` | Prerequisite for deploy, not for authoring. Also completes half of template pivot step 3. |
| **S2** | Author `flair-hr/agentops-platform-flairhr` — instance + both projects + daily bughunt | new repo | **This spec** |
| **S3** | Cluster bring-up + first verified bughunt run | new repo | Needs a host, the age key, the machine-user PAT, model credentials |

S2's deliverable is a repo that passes `./scripts/validate-manifests.sh`, renders under
`kubectl kustomize clusters/ops`, and is reviewable as a single PR diff. It is not a
running system.

### Known blockers carried into S3

1. **The engine's Helm charts are OCI artifacts in the same registry as its images**
   (`oci://…/engine`, `oci://…/project-worker`). The flair cluster cannot render the
   `engine` Application at all without registry access — this is not merely a
   pull-secret detail. S1 must land before S3.
2. **`.sops.yaml`'s age recipient is a placeholder** until S3 (§4). No `*.enc.yaml`
   can be created in the repo before then.
3. **No real secrets exist in the repo.** The machine-user PAT, model credentials,
   Grafana admin, Postgres password and Temporal wiring are all S3 operator steps.

## 3. Repo creation

A **fresh repo, not a fork of `agentops-platform`.** A company org should not carry a
fork relationship to a personal private repo, and forks invite accidental cross-org
PRs.

Sequence:

1. Operator creates the empty repo `flair-hr/agentops-platform-flairhr` (Claude has no
   `gh` token in this environment — see `CLAUDE.md`).
2. `main` receives one commit: the verbatim template snapshot at
   `agentops-platform@67e0e6a`, message
   `chore: instantiate from agentops-platform @ 67e0e6a`.
3. All flair-specific work lands on branch `feat/flairhr-instance` and merges as PR #1,
   so the entire instantiation — scrub, stack changes, both projects — is one
   reviewable diff against a known-good baseline.

`git@github.com:flair-hr/agentops-platform-flairhr.git` is correct for the local git
remote. It must **never** appear as an ArgoCD `repoURL` (§4).

## 4. Identity scrub

48 `est1908` references exist across `clusters/`, `bootstrap/`, `scripts/`,
`.sops.yaml` and `.github/`.

| What | From | To |
|---|---|---|
| `repoURL` — every Application + `bootstrap/root-app.yaml` | `https://github.com/est1908-agentic-ops/agentops-platform.git` | `https://github.com/flair-hr/agentops-platform-flairhr.git` |
| Engine images + `oci://` chart repoURLs + Image Updater registry | `gitactions.est1908.top/agentic-ops` | `ghcr.io/est1908-agentic-ops` (public, per S1) |
| Public base host | `agentic-ops.est1908.top` | `agentops.flair.hr` **and** `agentic-ops.flairhr.est1908.top` (§6) |
| Internal `*.lab` hosts | present in temporal/grafana/mailpit ingresses | removed with their components (§5) |
| `.sops.yaml` age recipient | operator's personal age key | `__FLAIR_AGE_RECIPIENT__` placeholder; path rules unchanged |
| `secrets/**` | real SOPS-encrypted values | `*.example.yaml` shapes only |
| `scripts/validate-manifests.sh` check 1 | hardcoded `est1908-agentic-ops` | `flair-hr` |

**`repoURL` must be the HTTPS form.** Per `CLAUDE.md`, the `git@github.com:` form makes
ArgoCD fail with `authentication required: Repository not found`; the Application then
reads `Sync: Unknown` and silently stops reconciling while health may still report
Healthy. A token-based HTTPS repository credential is what ArgoCD gets.

**`validate-manifests.sh` check 1 is a trap if copied verbatim.** Line 29 greps for
`repoURL:\s*["']?git@github\.com:est1908-agentic-ops`. In the flair repo that pattern
never matches, so an SSH `git@github.com:flair-hr/...` repoURL passes CI — the exact
mistake the check exists to catch, now with false confidence attached. Re-point it to
`flair-hr` (and its error message to the flair HTTPS URL). Generalising the pattern to
any `git@github\.com:` is acceptable and slightly more robust.

**No real secrets in the repo.** The template already ships
`secrets/engine/github-token.example.yaml` as a plaintext shape reference that is never
SOPS-encrypted, never referenced by a generator, and never applied. The flair repo
follows the same rule for every secret it will eventually need. Consequence:
`engine-secrets`' `secret-generator.yaml` lists no real files at authoring time, and
`validate-manifests.sh` check 2 (KSOPS-referenced files exist) passes trivially.

## 5. Platform stack

**Kept:** `namespaces`, `postgres`, `postgres-exporter`, `temporal`, `alloy`, `loki`,
`tempo`, `prometheus`, `grafana`, `cert-manager`, `letsencrypt`,
`argocd-image-updater`, `engine`, `engine-secrets`, `managed-projects`, `projects`,
`project-workers`.

**Dropped:** `technitium`, `step-ca`, `mailpit`, and `clusters/ops/projects/example/`.
Each removal deletes the directory, its `clusters/ops/kustomization.yaml` entry, and
any ingress host referencing it. Technitium and step-ca exist to serve the `*.lab`
internal zone on a single node; the flair instance uses real public DNS and Let's
Encrypt instead. MailPit is a catch-all SMTP sink with no consumer in a bughunt-only
instance. `example/` is the template's placeholder project and is replaced by the two
real ones (§7) — its two `configMapGenerator` entries go too, or check 5 fails.

Observability is kept deliberately: the engine exports OTel spans to Alloy
(`otelExporterOtlpEndpoint` in `clusters/ops/engine/values.yaml`), and a bughunt run
that produces zero findings is far easier to diagnose from a trace than from pod logs.

### 5.1 ArgoCD Image Updater

Kept, at the operator's explicit direction, and re-pointed at the public registry in
three places:

- `clusters/ops/platform/argocd-image-updater/values.yaml` — `prefix`, `api_url`
- `clusters/ops/engine/application.yaml` — the four `image-list` annotation entries
  (`worker`, `agent-runner`, `control`, `gateway`)
- `clusters/ops/engine/values.yaml` — `image.repository`

Two consequences are recorded rather than left implicit.

**Registry credentials may become dead configuration.** The current value is
`credentials: pullsecret:dev-agents/registry-credentials`, and a `credentials:` line
pointing at a Secret that does not exist breaks the updater. Against a public registry
there may be no pull secret at all. Whether GHCR permits the anonymous Bearer-token
flow for public packages is an **S3 verification item**. If credentials are dropped,
`clusters/ops/platform/argocd-image-updater/registry-rbac.yaml` — the Role and
RoleBinding granting the updater `get` on `registry-credentials` in `dev-agents` — is
dead too and goes with it. S2 authors the `credentials` line as-is with a comment
marking it S3-conditional; it is not load-bearing until the cluster exists.

**Engine rollback is imperative, not `git revert`.** Under commit-free `argocd`
write-back the deployed image sha lives in the live Application's Helm parameters, not
in git. Rolling back means pinning a sha there. This is a deliberate trade the operator
accepted in exchange for unattended engine updates.

**Image Updater never bumps the chart `targetRevision`.** It updates image tags only.
Any engine change touching `charts/engine/**` therefore requires a manual
`targetRevision` bump in `clusters/ops/engine/application.yaml` to the merge sha, or
the cluster runs new image code against an old chart. This exact failure crash-looped
the homelab worker with `ENOENT /etc/managed-projects` when the ConfigMap-reading image
landed on a chart with no volume mount and no `secrets:get` RBAC. A code-only engine
change needs no bump. **This rule belongs in the flair repo's `CLAUDE.md`**, not only
in this spec — it is an operational rule an agent must read before touching engine
pins.

`bootstrap/root-app.yaml` already carries the required `ignoreDifferences` patch on
`/spec/sources/0/helm/parameters`; without it root's `selfHeal` reverts the write-back
within seconds. Because a fresh bootstrap applies root from git, the flair instance
gets this correct from the first apply and needs no live-object retrofit.

## 6. DNS and TLS

One primary host plus one operator-controlled alias, so the platform is reachable
before flair IT delegates DNS.

| Component | Primary | Alias |
|---|---|---|
| Gateway | `agentops.flair.hr` | `agentic-ops.flairhr.est1908.top` |
| Console | `console.agentops.flair.hr` | `console.agentic-ops.flairhr.est1908.top` |
| Temporal UI | `temporal.agentops.flair.hr` | `temporal.agentic-ops.flairhr.est1908.top` |
| Grafana | `grafana.agentops.flair.hr` | `grafana.agentic-ops.flairhr.est1908.top` |

`temporalUiBaseUrl` in `clusters/ops/engine/values.yaml` points at the **alias** host,
since that is the one resolving on day one.

**TLS: one Certificate per host, never one spanning both.** With both hosts listed in a
single `tls` entry, Let's Encrypt HTTP-01 must satisfy every name on the certificate —
so while `agentops.flair.hr` has no A record, the whole issuance fails and the working
alias host loses TLS too. Separate `tls` entries with separate secret names isolate the
failure: the alias serves valid TLS immediately, and each flair host picks up its own
certificate whenever its A record appears.

flair IT dependency: four A records under `agentops.flair.hr` (or one wildcard
`*.agentops.flair.hr` plus the apex) pointing at the cluster's ingress IP. The alias
records are the operator's to create.

## 7. Managed projects

Both projects are **Tier-1**: no `worker.yaml`, no dedicated worker Deployment, agents
run on `ENGINE_QUEUE`. Neither directory matches the `project-workers` ApplicationSet's
`clusters/ops/projects/*/worker.yaml` glob, so neither gets a Tier-2 Application.

```
clusters/ops/projects/employee-hub-monorepo/{project.yaml, agentops.json}
clusters/ops/projects/salesforce-package/{project.yaml, agentops.json}
```

`project.yaml` for each carries only platform wiring:

| Field | employee-hub-monorepo | salesforce-package |
|---|---|---|
| `project` | `employee-hub-monorepo` | `salesforce-package` |
| `repo` | `flair-hr/employee-hub-monorepo` | `flair-hr/salesforce-package` |
| `tokenSecret` | `github-token` | `github-token` |

Both register in `clusters/ops/projects/kustomization.yaml` — four
`configMapGenerator` entries (`<slug>__project.yaml`, `<slug>__agentops.json`), with
`example/`'s two removed. Kustomize cannot glob a directory, so this registration is
mandatory and `validate-manifests.sh` check 5 enforces it.

### 7.1 Deliberate omissions

`image`, `services`, `initCommands`, `fastVerifyCommands`, `fullVerifyCommands`,
`autoMerge`, `stages` and `escalation` are **all omitted** from both `agentops.json`
files. `whiteboxBugHunt` runs no verify commands and needs no project toolchain image —
the agent runs in the shared agent-runner image, reads a clone, and files issues. Its
only project-config reads are `routing.bughunt`, `tiers`, and `brakes.maxTokens`
(`agentops-engine/packages/workflows/src/whitebox-bughunt.ts`). Adding verify commands
now would be config that nothing executes and nothing validates. They arrive with
devCycle.

`autoMerge` omitted means `disabled` via `DEFAULT_PROJECT_CONFIG`.

### 7.2 GitHub authentication

A **machine user with a classic PAT, in one shared Secret.** A bot account (e.g.
`flair-agentops`) is added to the `flair-hr` org with access to exactly these two
repos; a classic PAT with `repo` scope is stored as the `github-token` Secret's
`GITHUB_TOKEN` key; both `project.yaml` files name it via `tokenSecret`.

This is not the strongest option available, and the reasoning is worth recording:

- **GitHub App auth is not supported by the engine.**
  `agentops-engine/packages/activities/src/kube-token-resolver.ts` reads a static
  `GITHUB_TOKEN` key from the Secret named by each project. App-based auth needs a JWT
  → installation-token minting and refresh loop that does not exist. Adding it is its
  own sub-project.
- **A machine user beats a personal PAT** on handover: it is not tied to the operator's
  account, it does not grant the cluster everything the operator can see across
  `flair-hr`, and revocation is one click.
- **Per-project fine-grained PATs remain an available upgrade** — the mechanism is
  already per-project by Secret name, so tightening to `contents:read` +
  `issues:write` per repo is a config change, not a code change.

Creating the PAT is an S3 operator step. It must never appear in the repo or in an
agent transcript.

### 7.3 Data-egress note

Both repos are flair.hr production source for an HR SaaS product. Whitebox bughunt
sends repository contents to a model provider by construction. §8 constrains *which*
provider; whether that egress is acceptable at all is an organisational decision
outside this spec's authority to make. It is called out so the decision is explicit
rather than accidental.

## 8. Model routing — pinned to Anthropic

The global `bughunt` tier is:

```
bughunt: [ {claude, claude-sonnet-5, high}, {pi, openrouter/deepseek-v4-pro} ]
```

Entry order is both the primary preference and the session-limit fallback chain. So on
any Anthropic session limit, flair HR-SaaS source code would be re-sent through
OpenRouter to a third-party model — as a silent retry, with no decision point.

Both projects therefore carry a project-local override:

```json
"routing": { "bughunt": { "tier": "bughunt", "effort": "high" } },
"tiers":   { "bughunt": [ { "backend": "claude", "model": "claude-sonnet-5", "effort": "high" } ] }
```

Project-local tiers win over global tiers on name collision (`resolveTier`,
`agentops-engine/packages/policies/src/resolve-tier.ts`). With no fallback entry, a
session limit fails the run — which is the correct failure mode for company source. A
missed night is cheap; unreviewed third-party egress is not.

## 9. Bughunt schedules

Daily, `timezone: Europe/Zagreb`, `overlap: skip` (the schema default — a run that
overruns does not stack a second one). Staggered so the two repos never contend for
agent-runner Job capacity or the Anthropic session, and both finish before the workday.

- **employee-hub-monorepo** — one agent, `0 2 * * *`
- **salesforce-package** — five agents, `0 4 * * 1` … `0 4 * * 5`, one slice per weekday

### 9.1 Why salesforce-package needs a rotation

`salesforce-package` has 4,841 `.cls` files; `flair-monolith/main/default` alone holds
1,252. Against that, `whiteboxBugHunt` hard-caps a run at 30 minutes of agent time
(`timeoutMs: 1_800_000`, `whitebox-bughunt.ts`) with a 200k-token brake.

**The rotation narrows the search space so the agent's own prioritisation is
meaningful. It does not achieve coverage, and this spec does not claim it does.** Even
a single slice exceeds what one run can read closely. What makes repetition productive
is `findingFingerprint` dedupe in `createIssue`: re-treading a slice files nothing new,
so findings accumulate across weeks instead of duplicating.

Genuine coverage would need a Tier-2 project worker running a custom sharding workflow
that fans out across packages. That is future work, explicitly out of scope, and worth
revisiting once the daily cadence has proven its signal-to-noise ratio.

| Day | Slice | ~classes |
|---|---|---|
| Mon | `sfdx-source/flair-shared` — the Selector/Criteria/security foundation every other package depends on | 353 |
| Tue | `sfdx-source/flair-monolith/main/default` | 1,252 |
| Wed | `sfdx-source/flair-monolith` feature dirs except `main` (recruiting, absences, workflows, shiftPlanning, timeBalances, integrations, docgen, compensationManagement, workload, calendar, …) | ~580 |
| Thu | 2GDP feature packages: `flair-scheduler`, `flair-objectives`, `flair-sharedEmployeeComponents`, `flair-approvals`, `flair-positionManagement`, `flair-skills`, `flair-extraFields`, `flair-calibration`, `flair-analytics`, `flair-salaryManagement` | ~414 |
| Fri | Exposure surface: remaining small packages (`flair-timeBalance`, `flair-notifications`, `flair-lms`, `flair-alerts`, `flair-compensation-rules`, `flair-smartSearch`, `flair-employeeSession`, `flair-emails`, `flair-lightningOut`, `flair-translations`, `flair-roles`, `flair-expenses`, `flair-labels`, `unpackaged`) + LWC/Aura across all packages + `permissionSets/` | ~165 + UI |

Monday leads with `flair-shared` deliberately: a defect in `Selector`/Criteria is a
defect in every caller.

`sfdx-source/flair-tests` (1,986 classes) is **not** a slice. Bughunt's job is
production defects; test-hygiene rules (`SeeAllData=true`, missing assertions) apply to
tests co-located with whichever slice is under review.

Agent names must be unique and kebab-case DNS-safe (`AgentSpecSchema`):
`bughunt-shared`, `bughunt-monolith-core`, `bughunt-monolith-features`,
`bughunt-packages`, `bughunt-exposure`.

## 10. Focus prompts

Each `input.focus` is grounded in the target repo's own `AGENTS.md`, so findings land as
violations of rules the team already agreed to rather than as an outside opinion.
`WhiteboxBugHuntManifestInputSchema` accepts `{ focus?: string }` and is `.strict()` —
no other input keys are permitted.

### 10.1 employee-hub-monorepo

A yarn-workspaces monorepo: `core` plus `packages/{server, web, kiosk, dashkit, e2e,
repository-codegen, salesforce-codegen}`. GraphQL codegen pipeline, TypeORM, JWT auth, a
documents API, Serverless/Express backend, React/Vite frontend.

Focus, priority-ordered:

1. Multi-tenant and authorization gaps — GraphQL resolvers or repository queries
   missing employee/company scoping; JWT verification or claim checks that can be
   bypassed.
2. The documents API — file access control and path traversal.
3. PII in logs, error payloads, or GraphQL error extensions.
4. TypeORM raw or query-builder SQL constructed from user input.
5. Secrets or credentials committed in code, fixtures, or `docker-compose.yaml`.

Explicit exclusions: generated code (GraphQL codegen output, `*.generated.*`,
`repository-codegen` and `salesforce-codegen` output, vendored `packages/dashkit`
assets) and low-level style issues — the repo's `AGENTS.md` states plainly not to care
about style, and honouring that keeps the filed issues credible. The prompt also
instructs the agent to read `SECURITY-AUDIT.md` first and not re-file findings already
recorded or accepted there.

### 10.2 salesforce-package

All five slices share one rule set, differing only in the directory scope named. Drawn
from its `AGENTS.md`:

- **Selector discipline** — plain SOQL outside test classes. Every query must go
  through `sfdx-source/flair-shared/shared/classes/Selector.cls` with Criteria classes;
  `whereRaw` is flagged.
- **`@AuraEnabled` misuse** — on non-controller methods, or taking nested classes as
  arguments instead of top-level DTOs.
- **`@InvocableMethod` visibility** — a surface declared `public` instead of `global` is
  invisible to subscriber-org Flows. Check the enclosing class, the method, any
  `Request`/`Response` wrapper classes, and their `@InvocableVariable` fields. This is
  a managed-package bug class that compiles, tests green, and silently fails customers.
- **Metadata hygiene** — `.cls` without an accompanying `-meta.xml` at apiVersion 66.
- **Naming limit** — class names over 36 chars, whose `+Test` counterpart would breach
  Salesforce's hard 40-char limit.
- **Singleton `getInstance`** — prohibited by the repo's rules.

Plus platform classics the rules file does not enumerate: SOQL or DML inside loops
(governor limits), missing CRUD/FLS enforcement (`WITH USER_MODE`,
`Security.stripInaccessible`), `without sharing` classes reachable via `@AuraEnabled`,
hardcoded record or org IDs, and `SeeAllData=true` in tests.

The prompt instructs the agent not to duplicate what `pmd-rulesets.xml` already
enforces — PMD runs in that repo's own CI, and re-filing its findings as issues is pure
noise.

Note for S3: that repo's main development branch is `dev`, not `main`. Bughunt only
needs a clone of the default branch, so this is informational, but it matters the moment
devCycle is enabled and PR targets start mattering.

## 11. Findings flow — safe by default

`whiteboxBugHunt` files issues labelled `['agentops', 'bug', 'whitebox']`
(`whitebox-bughunt.ts`), and `agentops` is `DEFAULT_TRIGGER_LABEL` — the label the
gateway uses to launch `devCycle`. Two independent brakes:

1. **No gateway webhook is installed on either flair repo.** The gateway is a webhook
   receiver, not a poller, so with no webhook there is no path from a labelled issue to
   a workflow start. This is the primary control.
2. **`gateway.triggerLabel: agentops-go`** in `clusters/ops/engine/values.yaml` (a chart
   value — `charts/engine/values.yaml`, consumed by `gateway-deployment.yaml`). Bughunt
   hardcodes `agentops`, so decoupling the trigger means a future webhook install
   **cannot retroactively arm an existing backlog** of bughunt issues into
   agent-authored PRs against flair production code. Opting a single issue into the dev
   loop becomes an explicit human relabel to `agentops-go`.

Brake 2 exists because brake 1 is all-or-nothing: without it, the day someone installs
the webhook, every open bughunt issue fires at once, and the only remedy is closing or
relabelling the backlog first.

`autoMerge` is `disabled` (§7.1), so even a deliberately triggered devCycle stops at an
open PR.

**S3 pre-flight:** confirm whether GitHub auto-creates the `agentops`, `bug` and
`whitebox` labels on issue creation, or pre-create them in both repos. An issue-creation
call that rejects unknown labels would fail every finding.

## 12. Verification

S2 is authoring work, so verification is static. All of the following must pass on the
`feat/flairhr-instance` branch before PR #1 merges:

1. `./scripts/validate-manifests.sh` — green. Covers the SSH-repoURL check (re-pointed
   per §4), KSOPS-referenced files existing, absence of the retired model gateway,
   `agentops.json` JSON validity, and project-field plus ConfigMap-coverage checks.
2. `grep -rn "repoURL" --include="*.yaml" clusters/ bootstrap/ | grep -v 'https://github.com'`
   — returns only the `oci://` chart references, which are registry-based sources and
   are expected not to match.
3. `grep -rn "est1908" clusters/ bootstrap/ scripts/ .sops.yaml .github/` — returns only
   the intentional alias hostnames (§6) and the public registry organisation (§4).
   Every other occurrence is an incomplete scrub.
4. `kubectl kustomize clusters/ops` — renders without error, catching dangling
   references to the dropped components (§5).
5. Both `agentops.json` files parse against the engine's `ProjectConfigSchema`. There is
   no cross-repo schema check today; §12.1's extension to check 4 covers the agent-spec
   fields that would otherwise fail only at reconcile time.

### 12.1 One check to add

Extend `validate-manifests.sh` check 4 beyond `jq empty` to validate agent specs:

- `workflow` is one of `devCycle`, `whiteboxBugHunt`, `platform` — i.e. `BUILTIN_WORKFLOWS`
  — or the project has a `worker.yaml` (a Tier-2 project may name its own workflow).
- `schedule` is `continuous` or a 5-field cron.
- Agent `name` values are unique within a file and kebab-case DNS-safe.

Six hand-written agent entries across two files is precisely where a typo survives
review, and today nothing static catches it — the failure surfaces at 02:00 as a
reconciler error. The check runs in CI via `.github/workflows/lint.yaml` and needs only
`jq`, which check 4 already requires and guards for.

## 13. Out of scope

- **S1** — publishing engine charts and images to a public registry.
- **S3** — host provisioning, `bootstrap.sh`, real secrets (age key, machine-user PAT,
  model credentials), DNS records, first verified bughunt run.
- GitHub App authentication in the engine (§7.2).
- devCycle, autoMerge, verify commands, or Tier-2 workers on either flair repo (§7.1).
- A sharding bughunt workflow for real `salesforce-package` coverage (§9.1).
- The remainder of template pivot step 3 on `agentops-platform` (`__TOKEN__`
  placeholders, `.template` sentinel, `check-customized.sh`, flipping the repo public).
  This instance is a hand-scrubbed copy; that it needed 48 manual substitutions is
  itself evidence for finishing the tokenization work.

## 14. References

- `docs/PROJECTS.md` — managed-project convention, `project.yaml` fields, the
  `managed-projects` ConfigMap, the shared `github-token` Secret.
- `.claude/skills/add-project/SKILL.md` — the onboarding procedure this spec's project
  work follows.
- `docs/superpowers/specs/2026-07-24-projects-as-gitops-design.md` — why the project
  registry is git-owned rather than a database.
- `docs/superpowers/specs/2026-07-15-agentops-platform-template-design.md` — the
  template pivot this instance is the first external consumer of.
- `agentops-engine/packages/workflows/src/whitebox-bughunt.ts` — the workflow being
  scheduled.
- `agentops-engine/packages/contracts/src/{project-config,agents-manifest}.ts` — the
  `agentops.json` schema both project configs must satisfy.
- `agentops-engine/packages/policies/src/resolve-tier.ts` — `DEFAULT_TIERS` and
  project-local tier precedence.
