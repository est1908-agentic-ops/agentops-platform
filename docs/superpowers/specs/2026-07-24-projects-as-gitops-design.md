# Projects as GitOps — design

Status: draft · 2026-07-24 · Owner: Artem

Builds on: [2026-07-15-agentops-platform-template-design.md](2026-07-15-agentops-platform-template-design.md) (the template pivot; this change folds into its template-ization step).
Supersedes for the platform side: agentops-engine's [2026-07-08-managed-project-registry-design.md](../../../../agentops-engine/docs/superpowers/specs/2026-07-08-managed-project-registry-design.md) — the DB-backed registry that this design retires.

## Context

The platform repo's founding law (README, `CLAUDE.md`) is: **this repo *is* the cluster** — everything ArgoCD deploys lives here, changes land by PR, rollback is `git revert`, and a wiped host rebuilds from the repo. The DB-backed **managed project registry** (agentops-engine's `managed_projects` table in Postgres, edited through the `control` console's `/api/projects` CRUD) is the one glaring exception:

- Onboarding a project is an invisible DB write, not a reviewable PR.
- If Postgres is lost, the project registry does **not** rebuild from git — a real hole in the "rebuild from the repo" guarantee.
- It carries bespoke machinery: an X25519 encrypt-only credential scheme, a control CRUD surface, and an ArgoCD ApplicationSet **plugin generator** that reaches back into the engine gateway at reconcile time (runtime coupling: gateway plugin route + `argocd-plugin-token`).

The recent **split** — the live personal lab forked out to `agentops-platform-homelab`, and this repo becoming the distributable template ("one platform repo per deployment, driving one or many project repos") — sharpens all three points. Telling a template adopter "after bootstrap, run these console commands to add your projects" is far less legible than "your projects are declared in your repo."

The registry's original justification was the **credential**: asymmetric crypto so the browser-facing console could *write* tokens without being able to *read* them. Under the platform-repo model that justification dissolves — the repo already stores every other secret (`github-token`, `claude-credentials`, `postgres`, …) as SOPS/age blobs decrypted only at deploy time. Moving project tokens there removes the console from the credential path **entirely**, a *stronger* "console can't read tokens" property than the crypto gave, with no custom crypto to maintain.

## Goal

Make a project's definition a **declarative, git-owned artifact** in the platform repo — reviewable by PR, rebuildable from git, and decoupled from any runtime service — while preserving the ability to onboard a repo you don't control without ever touching it. Bake the model into the template so adopters declare their projects in their own repo.

## Non-goals

- **Keeping a DB fallback.** The cut is clean: after homelab's live projects are migrated onto files, the engine's DB resolution path, the `control` CRUD, the gateway plugin, and the crypto are removed. (De-risking is by sequencing the migration, §5, not by a permanent fallback.)
- **A console write/CRUD surface for projects.** `control` becomes read-only for projects (§4). Onboarding is a PR.
- **Per-project chart/image version management.** Worker image + chart version handling stays exactly as today (ApplicationSet `targetRevision` + ArgoCD Image Updater per the template design). Out of scope.
- **A second tracker credential model, provider/subscription registry, keypair-rotation tooling** — all still deferred, as in the registry design's non-goals.
- **Bulk migration tooling as reusable software.** The homelab migration is a one-off extraction (§5), not a maintained command.

## Decisions (settled during brainstorm)

| Question | Decision |
|----------|----------|
| Authoritative source of project defs | **Git files in the platform repo**, not the DB |
| On-disk unit | **Directory per project**: `clusters/ops/projects/<project>/` holding `project.yaml` (wiring) + `agentops.json` (verbatim config) |
| Config storage | `agentops.json` stored as its **own file**, native format — same artifact the target repo would carry, parsed by the engine's existing loader; omit → fall back to reading it from the target repo |
| Credentials | **SOPS secrets** in `secrets/projects/<project>/`, referenced by name from `project.yaml`; the X25519 encrypt-only DB crypto retires |
| ApplicationSet generator | **git-files generator** over `clusters/ops/projects/*/`, replacing the gateway **plugin generator** (drops `argocd-plugin-token` + the gateway plugin route) |
| Engine runtime resolution | Reads a **`managed-projects` ConfigMap** (Kustomize-rendered from the same files, ArgoCD-synced), replacing the Postgres lookup; uniform across gateway/worker/cli |
| Worker config source | Per-project worker reads **its own entry from the mounted ConfigMap** (ApplicationSet passes only slug + secret refs), not the full config threaded through Helm values |
| DB fallback during migration | **None** — clean cut, protected by migrating homelab first (§5) |
| Console role | **Read-only** project view; CRUD + crypto retired |
| Sequencing | **Folded into the template-ization step** of the template pivot; the same engine change hits the live homelab cluster, so §5's migration is load-bearing |
| Vocabulary | **project**, never "product" (matches the engine's 2026-07-08 product→project rename); the stale empty `clusters/ops/products/` dir is renamed to `clusters/ops/projects/` |

## Design

### 1. The unit: a directory per project

```
clusters/ops/projects/
  broccoli/
    project.yaml        # platform wiring only
    agentops.json       # verbatim project config, native format
secrets/projects/
  broccoli/
    github-token.enc.yaml   # SOPS; K8s Secret named by project.yaml's tokenSecret
```

`project.yaml` is pure platform wiring:

```yaml
project: broccoli
repo: est1908-agentic-ops/broccoli
tokenSecret: github-token          # → secrets/projects/broccoli/github-token.enc.yaml (or a shared token)
taskQueue: broccoli                # optional; mirrors agentops.json .worker.taskQueue for the ApplicationSet
externalSecretRefs: [ ... ]        # optional; mirrors agentops.json .worker.externalSecretRefs
```

`agentops.json` is the project's config in its **native format** — byte-for-byte what the target repo would carry. This is what lets you onboard/work a repo without committing anything to it, and it means the engine parses it with the **existing** `load-project-config.ts` / `project-config.ts` loader — no new "extract config from a YAML sub-key" path. Omitting `agentops.json` makes the engine fall back to reading it from the target repo (preserves today's in-repo behavior for repos that carry their own).

`taskQueue` / `externalSecretRefs` in `project.yaml` mirror the `.worker` block so the ApplicationSet generator needs to read only one file; they are lifted from `agentops.json` at authoring time.

### 2. Two consumers, one source

**ApplicationSet → git-files generator.** `clusters/ops/project-workers/applicationset.yaml` switches from the `plugin` generator (which POSTed to the engine gateway) to a **git files generator** over `clusters/ops/projects/*/project.yaml`. Each match renders one `project-worker-<project>` Application, templating `project`, `taskQueue`, `externalSecretRefs`, and the worker image handling exactly as today. This deletes `project-workers/plugin-configmap.yaml`, the `argocd-plugin-token` secret + its `engine-secrets` wiring, and the gateway's `POST /api/v1/getparams.execute` route — the runtime coupling is gone.

**Engine runtime resolution → mounted ConfigMap.** A Kustomize `configMapGenerator` renders the `clusters/ops/projects/**` tree into a `managed-projects` ConfigMap in the engine namespace (mirroring the git layout: `<project>/agentops.json` + a small `<project>/project.yaml` wiring index per project). The engine's resolution flow — gateway webhook handler, worker `createProjectScopedPorts`, cli `engine start` — reads this mounted ConfigMap keyed by `repo`, replacing the `postgres-managed-project-store` lookup. The token comes from the SOPS-materialized K8s Secret named by `tokenSecret`.

- The **gateway** is multi-tenant (handles webhooks for every repo), so it needs every project's config (whole ConfigMap) and every project's token (all project token Secrets mounted).
- The **per-project worker** reads only its own slug's entry from the same mounted ConfigMap and gets only its own token via its chart's secret refs. Same code path, scoped read — configs aren't secret, so mounting the whole map is fine; tokens stay per-project.

The mounted ConfigMap refreshes within ~60s of a git change (kubelet sync), so the gateway must resolve **per task/webhook**, not cache the registry at boot.

### 3. Credentials: SOPS, not DB crypto

Each project's GitHub token becomes a SOPS secret (`secrets/projects/<project>/github-token.enc.yaml`) materialized into a K8s Secret via a ksops generator, exactly like `engine-secrets` and `project-workers-secret` today. `project.yaml.tokenSecret` names it. A homelab that runs a **single shared agents token** (there is already `secrets/forge/agents-github-token.enc.yaml`) is supported with no special-casing: every `project.yaml` just points `tokenSecret` at the same secret.

This retires the X25519 encrypt-only scheme in the engine (`resolveToken`, the public/private keypair, `projectCredentialPrivateKeySecretName` / `projectCredentialPublicKey` in `engine/values.yaml`). The console-can't-read-tokens property is preserved and strengthened: the console is no longer in the credential path at all.

Trade named honestly: token **rotation** becomes edit-secret + PR + ArgoCD sync, not an authenticated `PUT`. For a homelab / single-operator this matches every other secret in the repo and is acceptable.

This is, in effect, the **pre-DB static registry model reborn** — but with config in git-synced files instead of a hand-edited Helm value, so the "onboarding needs a manual `helm upgrade`" drawback that originally justified the DB is gone: ArgoCD auto-syncs the ConfigMap, Secret, and ApplicationSet-generated worker. Onboarding = a PR.

### 4. Console → read-only

`control` lists projects by reading the same source (the `managed-projects` ConfigMap, or the git files) and links each to its repo/`project.yaml` for edits. Retired: `GET/POST/PUT/DELETE /api/projects` write routes, the `engine project add|update|remove` CLI writes (keep `list`/`show` as read-only conveniences), and the crypto. A `.claude/skills/add-project` skill scaffolds a project directory (`project.yaml` + `agentops.json`) and the token-secret stub, then opens the PR — mirroring the template's `customize-instance` skill, keeping onboarding a one-command experience without a write API.

### 5. Migration — homelab DB→git, clean cut

Because the engine change removes the DB path and the live homelab cluster runs the same engine, homelab's projects (currently **only** in Postgres — its `clusters/ops/products/` is empty, no static registry in `engine/values.yaml`) must be on files before the engine cutover lands. No permanent fallback; the safety is in ordering:

1. **Extract (this precedes any engine change).** On the cluster host, read `managed_projects` (non-secret columns only) and generate `clusters/ops/projects/<project>/{project.yaml, agentops.json}` in the homelab repo, opened as a **config-only PR** (the files are inert until the wiring lands). See the operator prompt kept alongside this spec / in the plan. Tokens are **not** extracted through any automated path — the operator creates each `secrets/projects/<project>/github-token.enc.yaml` (decrypting the DB blob with the private key via the engine's `resolveToken`, or re-minting a PAT).
2. **Verify coverage.** Every live `managed_projects` row has a matching project directory and a token secret. A validation check asserts every `project.yaml.tokenSecret` resolves to an existing secret.
3. **Land the wiring + cutover together.** ApplicationSet → git-files generator, the `managed-projects` ConfigMap generator, and the engine reading the ConfigMap (DB path removed). At this point the DB registry is dead; drop the `managed_projects` table, the control CRUD, the gateway plugin route, and the crypto.

`config`-null rows (config read from the repo today) get a `project.yaml` with no `agentops.json` and keep falling back to the target repo — flagged in the migration PR for manual confirmation.

### 6. Scope — repos touched

**Platform (template + homelab):**
- `clusters/ops/projects/` (rename from empty `products/`); `project.yaml` + `agentops.json` per project.
- `managed-projects` ConfigMap generator + kustomization wiring; mount into the engine (worker/gateway) via `engine/values.yaml`.
- `secrets/projects/` + a ksops generator (or extend `project-workers-secret`).
- `project-workers/applicationset.yaml` → git-files generator; delete `plugin-configmap.yaml`; remove `argocd-plugin-token` from `engine-secrets`.
- `engine/values.yaml`: drop `projectCredentialPrivateKeySecretName` / `projectCredentialPublicKey` / `projectCrudTokenSecretName` / `gateway.argocdPluginTokenSecretName`; add the ConfigMap mount.
- Docs (`README`, `CUSTOMIZE`, `GETTING-STARTED`), `add-project` skill, validation check.

**Engine (~half a dozen packages):**
- Add a ConfigMap/file-backed resolver ahead of / replacing `packages/activities/resolve-managed-projects.ts` + `postgres-managed-project-store.ts`; consumed by `packages/gateway`, `packages/worker/src/main.ts`, `packages/cli/src/main.ts`, `packages/ports/src/github/project-scoped-ports.ts`.
- Remove control CRUD (`packages/control`), the gateway plugin route, the crypto, and the `managed_projects` store + `contracts/managed-project.ts` write side.
- Reconcile `packages/workflows/reconcile-all-projects.ts` against the new source.

## Failure modes

- **Big coordinated change on a mid-flight pivot** (the "fold in now" call) — engine + template + homelab move together. Mitigated by §5 sequencing: land the inert config PR first, verify coverage, then the wiring/cutover; the config files change nothing until read.
- **Gateway missing a token before a repo's webhook fires** → that repo's webhook fails to resolve credentials. Same hazard class as the existing "DB must exist before the chart bump" warnings in `engine/values.yaml`. The §5 validation check (every `tokenSecret` resolves) is the guard; `add-project` scaffolds the secret stub so it isn't forgotten.
- **ConfigMap staleness (~60s)** → a just-added project isn't resolvable for up to a mount-refresh interval. The gateway resolves per task, so it self-heals; acceptable for onboarding latency.
- **`config`-null project** → engine falls back to the target repo's `agentops.json` as today; only breaks if that repo lacks the file, which is unchanged from current behavior.
- **A bad `agentops.json` edited into git** → caught by `scripts/validate-manifests.sh` extended to parse each `agentops.json`, before ArgoCD renders the ConfigMap. Rollback is `git revert` (config is back under git, unlike the engine image version).

## Verification

- **Extraction round-trip:** the migration PR's generated `agentops.json` for each project, re-parsed by the engine loader, equals the DB `config` (semantic equality). Every live `managed_projects` row maps to exactly one project directory.
- **ApplicationSet:** with the git-files generator, `kubectl get applicationset project-workers -n argocd` produces one `project-worker-<project>` per directory, all `Synced/Healthy`, with no gateway plugin token in play.
- **Engine resolution:** a webhook for a migrated repo resolves repo + token + config from the ConfigMap/Secret (no DB query); a per-project worker reads its own config from the mounted ConfigMap.
- **Clean cut:** after cutover, the `managed_projects` table can be dropped and the gateway plugin route removed with no functional change; `control` shows the read-only list.
- **DR:** wipe Postgres → the project registry is fully reconstructable from the repo (the property the DB model lacked).
- **Template:** a fresh instance from the template ships with `clusters/ops/projects/` + `*.example` project dir; `check-customized.sh` / `validate-manifests.sh` pass; `add-project` scaffolds a working project directory.

## Rollout

Folded into the template pivot's template-ization step; sub-steps in order:

1. **Homelab extraction PR** — DB→git config files (config-only, inert). Operator creates the token secrets.
2. **Verify coverage** — every project on files + token secret; validation check green.
3. **Wiring + engine cutover** — ApplicationSet git-files generator, `managed-projects` ConfigMap, engine reads it, DB path + control CRUD + gateway plugin + crypto removed. Lands on homelab first (it's live), then baked into the template.
4. **Console read-only + `add-project` skill + docs** — the adopter-facing onboarding surface.
