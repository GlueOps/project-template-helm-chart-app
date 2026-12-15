# Architecture Patterns

## Shared Helpers (`_helpers.tpl`)

- **`chart.jobSpec`** — Data-driven helper rendering JobSpec fields for both Job and CronJob. Uses `$intFields`, `$stringFields`, and `$objectFields` lists. To add a new K8s JobSpec field, append to the appropriate list.
- **`chart.imagePullSecretName`** — Resolves registry pull secret for pod templates. Precedence: per-job `cronJob.jobs.*` / `job.jobs.*` → workload `imagePullSecrets` (`deployment`/`statefulSet`/`cronJob`/`job`) → `image.pullSecrets`. Selection is `hasKey` + non-null at every level, so the levels behave uniformly: a set value wins even when empty, `""` opts out (no pull secret, lower levels ignored), `null`/absent inherits. Requires string secret names; guards `image` map access when `.Values.image` is null.
- **`chart.jobPodGlobals`** — `pick` allowlist for cronJob/job global → pod context merge. Scoped to `imagePullSecrets` only; broadening it changes pod rendering for existing tenants on upgrade and must be a deliberate, versioned change.
- **`chart.jobEntryEnabled`** — Validates `jobs.<name>.enabled` is boolean when set.
- **`chart.containerStringList`** — Renders container `command`/`args` items as JSON strings, one `- "item"` line each; null, map, list and non-list values fail with the values path (gotcha 13). Used by `_podTemplate.tpl` for `image.command/args` and the per-workload lists.
- **User-supplied free text in templates** — Render with `toRawJson` (`configmap.yaml`, `chart.containerStringList`), not bare `{{ . }}`, `toYaml` or `toJson` (gotcha 13). The remaining bare interpolations in `_podTemplate.tpl` / `statefulset.yaml` are enum- or name-valued and were left alone on purpose: changing them rolls every pod template (gotcha 9).
- **`chart.renderLabels`** — Dual-format helper supporting both map (`{key: val}`) and list (`[{key: k, value: v}]`) formats. Used for both labels AND annotations (name is misleading but intentional). Only map format is documented to users; list format exists for backwards compatibility.
- **`chart.commonLabels` / `chart.commonAnnotations`** — Metadata for top-level resources. Always include `helm.sh/chart` (`<chart>-<version>`), plus `app.kubernetes.io/managed-by` etc.
- **`chart.podTemplateLabels` / `chart.podTemplateAnnotations`** — Metadata for pod templates (used only by `_podTemplate.tpl`). Labels are the common labels minus `helm.sh/chart`. Annotations are the constant `glueops.dev/chart: <.Chart.Name>` followed by `.Values.commonAnnotations` (the constant is skipped when `commonAnnotations` sets the same key, so the user value wins without a duplicate key); never `helm.sh/chart`. A chart-version bump therefore changes no pod template. No values flag toggles this.
- **`chart.valuesCommonLabels` / `chart.valuesCommonAnnotations`** — Just the user-supplied `.Values.commonLabels` / `.Values.commonAnnotations`. Shared building blocks of the common and pod-template helpers; `chart.commonLabels` / `chart.commonAnnotations` output is unchanged by this split.
- **`chart.appLabels`** — Selector labels only (used in `matchLabels`). Never add mutable fields here.
- **`chart.deploymentLabels` / `chart.deploymentAnnotations`** — Empty extension points in `_helpers.tpl`, included only in the Deployment's own metadata. They exist so users can override them. Don't delete.
- **`chart.workloadMetadata`** — Renders `deployment.workloadLabels/workloadAnnotations` and `statefulSet.workloadLabels/workloadAnnotations` on the workload object's `metadata` only (never the pod template, never the selector), map or list form via `chart.renderLabels`; null renders nothing, any other kind fails with the values path and workload name. Entries are validated first (list items must be `{key, value}` maps, values scalar, no repeated key) and a key already rendered on the object by the `reserved` templates (`chart.commonLabels`/`chart.commonAnnotations` and the empty `chart.deployment*` helpers) fails instead of emitting a duplicate YAML key; pass `reserved` when adding a call site. `<workload>.labels` / `<workload>.annotations` are the pod-template pair.

## Label Hierarchy (precedence: last wins)

1. `commonLabels` (chart-level)
2. Global resource labels (`job.labels`, `cronJob.labels`)
3. Per-job labels (`jobs.<name>.labels`)

## Configuration Override Pattern

Global values cascade to per-job values. Per-job overrides global:
```yaml
job:
  backoffLimit: 6        # global default
  jobs:
    my-job:
      backoffLimit: 2    # overrides global
```

A workload-global `cronJob.imagePullSecrets` / `job.imagePullSecrets` is merged into each job's pod context via `chart.jobPodGlobals` (allowlist scoped to `imagePullSecrets` only — not other pod fields, `labels`/`annotations`, or JobSpec). Set `cronJob.jobs.<name>.enabled: false` (boolean) to skip a job defined in shared values.

## Zero-Value Safety

Use `hasKey` (not bare `if`) for numeric fields where `0` is valid:
```
{{- if hasKey $job "backoffLimit" }}    # correct: allows 0
{{- if $job.backoffLimit }}             # wrong: treats 0 as false
```

## Context Mutation Prevention

In `range` loops, use `deepCopy` before `merge` to prevent data leaking between iterations:
```
{{- include "chart.commonLabels" (merge (deepCopy $) (dict "suffixName" $name)) | indent 4 }}
```
The second arg to `merge` (source) is NOT mutated — only the first arg (destination) is. So `$job` as a source arg is safe without deepCopy.

## Pod Template Routing

`_podTemplate.tpl` handles all workload types via the `resourceType` field in the context dict. Each type has different branching:
- **deployment/statefulSet**: uses `chart.serviceAccountName` helper
- **job**: `restartPolicy` defaults to `Never`, labels include `resource-type: job`
- **cronJob**: `restartPolicy` defaults to `OnFailure`, labels include `resource-type: cronjob`

Pod template metadata must not depend on `.Chart.Version`: a change rolls every Deployment/StatefulSet and makes `helm upgrade` fail for existing Jobs (`spec.template` is immutable). Use `chart.podTemplateLabels` / `chart.podTemplateAnnotations` there, never `chart.commonLabels` / `chart.commonAnnotations`.

Pod-template annotations are never empty: `chart.podTemplateAnnotations` always emits `glueops.dev/chart: <.Chart.Name>` (chart name, never the version). With an empty annotations map, Argo CD's default client-side diff reports annotations added outside the chart (`kubectl rollout restart`, Argo CD "Restart", Stakater Reloader) as perpetual OutOfSync; a non-empty chart-owned map stays Synced (verified on a real Argo CD). Don't remove the constant or make it conditional, and never put a chart-version-derived value there.

## Job vs CronJob Paths

- Job fields: `spec.*` (e.g., `spec.backoffLimit`)
- CronJob fields: `spec.jobTemplate.spec.*` (e.g., `spec.jobTemplate.spec.backoffLimit`)

This affects both templates and test assertions.
