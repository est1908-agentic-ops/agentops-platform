# Projects as GitOps — Phase 2: runtime wiring (platform) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Wire the platform repo so ArgoCD (a) renders the git-owned `clusters/ops/projects/**` files into a `managed-projects` ConfigMap the engine reads, and (b) deploys each project's Tier-2 worker from its `worker.yaml` via a git-files ApplicationSet — retiring the gateway plugin generator and the X25519/CRUD secret wiring.

**Architecture:** The `clusters/ops/projects/<slug>/` files (already populated by the homelab migration PR) get two consumers: a Kustomize `configMapGenerator` (→ `managed-projects` ConfigMap in `dev-agents`, mounted by the engine per the companion engine plan) and an ArgoCD `ApplicationSet` git-files generator over `*/worker.yaml`. This deletes the gateway plugin ConfigMap + `argocd-plugin-token`, and strips the retired crypto/CRUD knobs from `engine/values.yaml` + `engine-secrets`.

**Tech Stack:** ArgoCD Application/ApplicationSet, Kustomize `configMapGenerator`, KSOPS, the existing `scripts/validate-manifests.sh`.

Design spec: `docs/superpowers/specs/2026-07-24-projects-as-gitops-design.md`. Companion (must land together, homelab-first): `../../agentops-engine/docs/superpowers/plans/2026-07-25-engine-projects-configmap-resolver.md`.

## Global Constraints

- **Land on homelab first, together with the engine change**, then port to the template. This changes live cluster behavior; it must not merge before the migration PR (#6) is merged and the `github-token` secret exists.
- **repoURL HTTPS only** — `https://github.com/est1908-agentic-ops/agentops-platform-homelab.git` (homelab) / the template's own URL; never the `git@` SSH form (`validate-manifests.sh` check 1).
- **Secrets stay SOPS-encrypted**; no plaintext under `secrets/`.
- **Vocabulary is `project`.** `<slug>` = `slugifyProject(project)` = the project directory name = ArgoCD release/Application name.

## Shared contract (identical in the engine plan)

- On disk `clusters/ops/projects/<slug>/`: `project.yaml` (`project`, `repo`, `tokenSecret`), optional `agentops.json` (verbatim config), optional `worker.yaml` (`image`, optional `taskQueue`/`replicas`, `externalSecretRefs`).
- **ConfigMap `managed-projects`** (ns `dev-agents`): keys `<slug>__project.yaml` and `<slug>__agentops.json` (double-underscore separator; no `worker.yaml`). Mounted read-only at `/etc/managed-projects` into the engine worker + gateway.
- **Token**: single shared `GITHUB_TOKEN` from Secret `github-token` (key `GITHUB_TOKEN`), reused for all projects.
- **ApplicationSet**: git-files generator over `clusters/ops/projects/*/worker.yaml`; params = the worker.yaml fields + `{{.path.basename}}` (= slug). One `project-worker-<slug>` per file → only projects with a Tier-2 worker get one.

## File Structure

- Create `clusters/ops/projects/kustomization.yaml` — `configMapGenerator` for `managed-projects`.
- Create `clusters/ops/managed-projects/application.yaml` — ArgoCD Application rendering the above into `dev-agents`.
- Modify `clusters/ops/project-workers/applicationset.yaml` — plugin generator → git-files generator over `*/worker.yaml`.
- Delete `clusters/ops/project-workers/plugin-configmap.yaml`.
- Modify `clusters/ops/kustomization.yaml` — add the managed-projects Application; drop the plugin-configmap resource.
- Modify `clusters/ops/engine-secrets/secret-generator.yaml` — drop `project-credential-key`, `control-crud-token`, `argocd-plugin-token`.
- Modify `clusters/ops/engine/values.yaml` — drop crypto/CRUD/plugin-token knobs; add `managedProjectsConfigMapName`.
- Modify `scripts/validate-manifests.sh` — check project files + configMap coverage.
- Modify `README.md` layout note / `docs/PROJECTS.md`, `clusters/ops/projects/example/*` — reflect the `worker.yaml` split (template repo only).

---

### Task 1: `managed-projects` ConfigMap generator + Application

**Files:** Create `clusters/ops/projects/kustomization.yaml`, `clusters/ops/managed-projects/application.yaml`; modify `clusters/ops/kustomization.yaml`.

- [ ] **Step 1: Create `clusters/ops/projects/kustomization.yaml`** (homelab's three projects; `platform` has no agentops.json):
  ```yaml
  apiVersion: kustomize.config.k8s.io/v1beta1
  kind: Kustomization
  namespace: dev-agents
  configMapGenerator:
    - name: managed-projects
      options:
        disableNameSuffixHash: true
      files:
        - agentic-ops-engine__project.yaml=agentic-ops-engine/project.yaml
        - agentic-ops-engine__agentops.json=agentic-ops-engine/agentops.json
        - agentic-ops-platform__project.yaml=agentic-ops-platform/project.yaml
        - artem-private-agents__project.yaml=artem-private-agents/project.yaml
        - artem-private-agents__agentops.json=artem-private-agents/agentops.json
  ```
  (`worker.yaml` is deliberately excluded — the ApplicationSet reads it, the engine does not. Onboarding a project appends its 1–2 file entries here; the `add-project` skill does this.)
- [ ] **Step 2: Create `clusters/ops/managed-projects/application.yaml`** — an ArgoCD Application, `source.repoURL` the HTTPS platform URL, `source.path: clusters/ops/projects`, `destination.namespace: dev-agents`, automated sync + `CreateNamespace=false` (dev-agents already exists). Mirror an existing platform Application's shape.
- [ ] **Step 3: Register it** — add `- managed-projects/application.yaml` to `clusters/ops/kustomization.yaml`.
- [ ] **Step 4: Verify** — `kustomize build clusters/ops/projects` emits one ConfigMap `managed-projects` in `dev-agents` with the five keys; `./scripts/validate-manifests.sh` passes.
- [ ] **Step 5: Commit** `feat(projects): managed-projects ConfigMap generator + Application`.

---

### Task 2: ApplicationSet → git-files generator; delete the plugin

**Files:** Modify `clusters/ops/project-workers/applicationset.yaml`; delete `clusters/ops/project-workers/plugin-configmap.yaml`; modify `clusters/ops/kustomization.yaml`.

- [ ] **Step 1: Rewrite the generator block** in `applicationset.yaml`:
  ```yaml
  spec:
    goTemplate: true
    generators:
      - git:
          repoURL: https://github.com/est1908-agentic-ops/agentops-platform-homelab.git
          revision: main
          files:
            - path: "clusters/ops/projects/*/worker.yaml"
  ```
- [ ] **Step 2: Update the template** so params come from `worker.yaml` + the path. The `project` param is the slug (`{{.path.basename}}`), matching the old `slugifyProject(project)`:
  ```yaml
    template:
      metadata:
        name: 'project-worker-{{.path.basename}}'
        namespace: argocd
      spec:
        project: default
        source:
          repoURL: oci://gitactions.est1908.top/agentic-ops/project-worker
          chart: project-worker
          targetRevision: "<keep the current pinned value>"
          helm:
            releaseName: '{{.path.basename}}'
            values: |
              project: {{ .path.basename | quote }}
              image: {{ .image | quote }}
              taskQueue: {{ default (printf "proj-%s" .path.basename) .taskQueue | quote }}
              replicas: {{ default 1 .replicas }}
              temporal:
                address: temporal-frontend.platform.svc.cluster.local:7233
                namespace: dev-agents
              otel:
                endpoint: http://alloy.platform.svc.cluster.local:4317
              {{- if .externalSecretRefs }}
              externalSecretRefs: {{ .externalSecretRefs | toJson }}
              {{- end }}
        destination: { server: https://kubernetes.default.svc, namespace: dev-agents }
        syncPolicy:
          automated: { prune: true, selfHeal: true }
          syncOptions: [CreateNamespace=true]
  ```
  (Removes the plugin generator, its `externalSecretRefs`-as-JSON-string handling, and the `if .externalSecretRefs` gateway-predates guard — the git generator yields a real list, rendered with `toJson`.)
- [ ] **Step 3: Delete** `clusters/ops/project-workers/plugin-configmap.yaml` and remove its line from `clusters/ops/kustomization.yaml`.
- [ ] **Step 4: Verify** — `kustomize build clusters/ops` renders (the ApplicationSet is valid); `./scripts/validate-manifests.sh` passes; grep confirms no `getparams`/`plugin-configmap`/`argocd-plugin-token` references remain in `clusters/ops`.
- [ ] **Step 5: Commit** `feat(project-workers): git-files generator over worker.yaml; drop gateway plugin`.

---

### Task 3: Strip retired knobs from engine values + engine-secrets

**Files:** Modify `clusters/ops/engine/values.yaml`, `clusters/ops/engine-secrets/secret-generator.yaml`.

- [ ] **Step 1: `engine/values.yaml`** — remove `projectCredentialPrivateKeySecretName`, `projectCredentialPublicKey`, `projectCrudTokenSecretName`, and `gateway.argocdPluginTokenSecretName` (+ their explanatory comments). Add `managedProjectsConfigMapName: managed-projects`. Confirm `githubTokenSecretName: github-token` stays. Leave `engineDb.*` (run-stats still use it).
- [ ] **Step 2: `engine-secrets/secret-generator.yaml`** — delete the three lines referencing `secrets/engine/project-credential-key.enc.yaml`, `secrets/engine/control-crud-token.enc.yaml`, and `secrets/engine/argocd-plugin-token.enc.yaml` (+ their comments). Keep `github-token` wiring if present; if the `github-token` secret's key isn't `GITHUB_TOKEN`, align it (the engine reads `GITHUB_TOKEN`).
- [ ] **Step 3: Verify** — `./scripts/validate-manifests.sh` (check 2 confirms every KSOPS-referenced file still exists; the removed files may be deleted from `secrets/engine/` separately or left unreferenced). `grep -rn "projectCredential\|projectCrudToken\|argocdPluginToken" clusters/ops` returns nothing.
- [ ] **Step 4: Commit** `chore(engine): drop crypto/CRUD/plugin-token wiring; add managedProjectsConfigMapName`.

---

### Task 4: Validation + template authoring surface

**Files:** Modify `scripts/validate-manifests.sh`; (template repo only) `clusters/ops/projects/example/*`, `docs/PROJECTS.md`.

- [ ] **Step 1: Extend `validate-manifests.sh`** — add a check: for each `clusters/ops/projects/*/`, `project.yaml` exists and (via `jq`-free grep or a yaml-to-json step is unavailable — use `grep -q`) contains `project:`, `repo:`, `tokenSecret:`; each `worker.yaml` present contains `image:`; and every `<slug>/project.yaml` + `<slug>/agentops.json` is listed in `clusters/ops/projects/kustomization.yaml` (catches a project added but not packed into the ConfigMap). Keep the existing check-4 JSON validation of `agentops.json`.
- [ ] **Step 2: Verify the guard** — add a throwaway `clusters/ops/projects/_bad/project.yaml` missing `tokenSecret`, confirm the script fails, remove it, confirm it passes.
- [ ] **Step 3: (template repo only) Update the example + docs** — split `clusters/ops/projects/example/project.yaml` (remove `taskQueue`/`externalSecretRefs`) and add `clusters/ops/projects/example/worker.yaml`; update `docs/PROJECTS.md`'s layout + field tables to describe `worker.yaml` and the `<slug>__` ConfigMap keys.
- [ ] **Step 4: Commit** `feat(validate,docs): project-file + configMap-coverage checks; worker.yaml docs`.

## Self-Review

- **Spec coverage:** ConfigMap (Task 1), ApplicationSet git-files swap + plugin removal (Task 2), values/engine-secrets cleanup (Task 3), validation + docs (Task 4). The engine-side resolver/chart/retirement is the companion plan.
- **Contract consistency:** ConfigMap name (`managed-projects`), key convention (`<slug>__<file>`), mount path (`/etc/managed-projects`), token (`GITHUB_TOKEN`/`github-token`), and the ApplicationSet source (`*/worker.yaml`, `{{.path.basename}}`) all match the engine plan verbatim.
- **Placeholder scan:** the `targetRevision` in Task 2 says "keep the current pinned value" — the implementer copies the literal from the existing `applicationset.yaml` (not a blank). No other placeholders.
- **Ordering:** whole plan is gated behind PR #6 merged + `github-token` secret present, and lands together with the engine plan, homelab-first (Global Constraints).
- **Known rough edge (accepted):** onboarding a project requires appending its file entries to `clusters/ops/projects/kustomization.yaml` (Kustomize `configMapGenerator` can't glob a directory). The `add-project` skill automates it; Task 4's coverage check catches a miss.
