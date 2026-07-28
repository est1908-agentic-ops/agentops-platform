#!/usr/bin/env bash
#
# Static validation of the GitOps manifests. Runs in CI (.github/workflows/lint.yaml)
# on every PR and locally via `./scripts/validate-manifests.sh`.
#
# Catches the classes of mistake that have broken the live cluster on merge to main,
# WITHOUT needing the SOPS age key (so it runs with zero secrets configured):
#
#   1. An ArgoCD Application repoURL pointing at GitHub over SSH. The repo is
#      private and ArgoCD has a token-based (HTTPS) credential only, so an SSH
#      repoURL fails with "authentication required: Repository not found" and the
#      app silently stops reconciling. See CLAUDE.md.
#   2. A KSOPS secret-generator referencing an encrypted secret file that was never
#      committed -- ArgoCD manifest generation then fails with
#      "no such file or directory" and the app goes Sync: Unknown.
#
# Runtime-only problems (e.g. a Helm value that's valid YAML but wrong, or a sync-wave
# ordering deadlock) are out of scope here -- the optional `render` job in the lint
# workflow does a full `kustomize build --enable-helm` when an age key is available.

set -euo pipefail

cd "$(dirname "$0")/.."

fail=0

echo "== check 1: ArgoCD Application repoURLs use the HTTPS URL =="
if matches=$(grep -rnE "repoURL:[[:space:]]*[\"']?git@github\.com:est1908-agentic-ops" \
      --include="*.yaml" clusters/ bootstrap/); then
  {
    echo "ERROR: SSH GitHub repoURL(s) found (repo is private, token-based HTTPS credential only):"
    echo "$matches"
    echo "  -> use https://github.com/est1908-agentic-ops/agentops-platform.git"
  } >&2
  fail=1
else
  echo "OK: no SSH GitHub repoURLs"
fi

echo
echo "== check 2: KSOPS-referenced secret files exist =="
while IFS= read -r gen; do
  dir=$(dirname "$gen")
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    if [ -f "$dir/$rel" ]; then
      echo "OK: $gen -> $rel"
    else
      echo "ERROR: $gen references a missing secret file: $rel" >&2
      fail=1
    fi
  done < <(grep -oE '\.\.(/[^[:space:]"'\'']+)+\.(enc\.)?ya?ml' "$gen" || true)
done < <(find clusters -name secret-generator.yaml | sort)

echo
echo "== check 3: retired model gateway is absent from deployable manifests =="
# grep, not rg: this script runs on stock runners (and adopter machines) that
# may not have ripgrep. `grep -r` skips .git by default only if we exclude it.
if matches=$(grep -rniE 'lite[ -]?llm|litellm' --exclude-dir=.git clusters/ops secrets); then
  echo "ERROR: retired model gateway reference(s) found:" >&2
  echo "$matches" >&2
  fail=1
else
  echo "OK: no retired model gateway references"
fi

echo
echo "== check 4: every project agentops.json is valid JSON =="
# Fail loudly if jq itself is missing, rather than reporting every file as
# "not valid JSON" (which is what `jq ... 2>&1` would mask on a runner lacking jq).
if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq not found on PATH -- cannot validate project agentops.json files" >&2
  fail=1
fi
shopt -s nullglob
any_project_config=0
for cfg in clusters/ops/projects/*/agentops.json; do
  any_project_config=1
  # `jq empty` = pure validity check (no output); avoids `-e`'s falsy-value edge.
  if command -v jq >/dev/null 2>&1 && jq empty "$cfg" 2>/dev/null; then
    echo "OK: $cfg parses"
  else
    echo "ERROR: $cfg is not valid JSON" >&2
    fail=1
  fi
done
if [ "$any_project_config" -eq 0 ]; then
  echo "OK: no project agentops.json files to check"
fi

echo
echo "== check 5: project.yaml / worker.yaml fields + managed-projects ConfigMap coverage =="
projects_kustomization="clusters/ops/projects/kustomization.yaml"
any_project_dir=0
for dir in clusters/ops/projects/*/; do
  any_project_dir=1
  slug=$(basename "$dir")
  proj="${dir}project.yaml"
  worker="${dir}worker.yaml"
  cfg="${dir}agentops.json"

  if [ ! -f "$proj" ]; then
    echo "ERROR: $dir is missing project.yaml" >&2
    fail=1
  else
    for field in project repo tokenSecret; do
      if grep -qE "^${field}:" "$proj"; then
        echo "OK: $proj has '${field}:'"
      else
        echo "ERROR: $proj is missing required field '${field}:'" >&2
        fail=1
      fi
    done

    if [ -f "$projects_kustomization" ] && \
       grep -qE "^[[:space:]]*-[[:space:]]*${slug}__project\.yaml=" "$projects_kustomization"; then
      echo "OK: $slug is registered in $projects_kustomization (project.yaml)"
    else
      echo "ERROR: $proj exists but ${slug}__project.yaml= is not listed in $projects_kustomization (configMapGenerator can't glob a directory -- add the entry by hand, or via the add-project skill)" >&2
      fail=1
    fi
  fi

  if [ -f "$cfg" ]; then
    if [ -f "$projects_kustomization" ] && \
       grep -qE "^[[:space:]]*-[[:space:]]*${slug}__agentops\.json=" "$projects_kustomization"; then
      echo "OK: $slug is registered in $projects_kustomization (agentops.json)"
    else
      echo "ERROR: $cfg exists but ${slug}__agentops.json= is not listed in $projects_kustomization" >&2
      fail=1
    fi
  fi

  if [ -f "$worker" ]; then
    if grep -qE "^image:" "$worker"; then
      echo "OK: $worker has 'image:'"
    else
      echo "ERROR: $worker is missing required field 'image:'" >&2
      fail=1
    fi
  fi
done
if [ "$any_project_dir" -eq 0 ]; then
  echo "OK: no project directories to check"
fi

echo
if [ "$fail" -eq 0 ]; then
  echo "All manifest checks passed."
else
  echo "Manifest validation FAILED -- see errors above." >&2
fi
exit "$fail"
