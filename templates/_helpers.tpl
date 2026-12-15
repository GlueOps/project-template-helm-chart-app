
{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "chart.name" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Define the name of the chart/application.
*/}}
{{- define "app.name" -}}
{{- .Values.appName | default .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
Define the version of the chart/application.
*/}}
{{- define "app.version" -}}
{{- .Values.appVersion | default .Chart.Version -}}
{{- end -}}

{{/*
Define the port of the chart/application.
*/}}
{{- define "app.port" -}}
{{- .Values.appPort | default .Values.image.port | default .Values.deployment.port | default 8080 -}}
{{- end -}}

{{/*
Allow the release namespace to be overridden
*/}}
{{- define "app.namespace" -}}
{{- .Values.namespaceOverride | default .Release.Namespace -}}
{{- end -}}

{{/*Create the name of the service account to use*/}}
{{- define "chart.serviceAccountName" -}}
{{- if hasKey .Values.serviceAccount "name" -}}
{{ .Values.serviceAccount.name }}
{{- else if and .Values.deployment.enabled (hasKey .Values.deployment.serviceAccount "name") -}}
{{ .Values.deployment.serviceAccount.name }}
{{- else if and .Values.statefulSet.enabled (hasKey .Values.statefulSet.serviceAccount "name") -}}
{{ .Values.statefulSet.serviceAccount.name }}
{{- else -}}
{{ include "app.name" . }}
{{- end -}}
{{- end -}}

{{/* Shared labels used for selector */}}
{{- define "chart.appLabels" }}
{{- if .suffixName }}
app.kubernetes.io/name: {{ printf "%s-%s" (include "app.name" .) .suffixName | trunc 63 | trimSuffix "-" }}
{{- else}}
app.kubernetes.io/name: {{ include "app.name" . }}
{{- end }}
app.kubernetes.io/version: {{ include "app.version" . | quote }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Pod template labels/annotations deliberately omit helm.sh/chart (<chart>-<version>):
any change to spec.template restarts the workload, so chart version bumps must not touch it.
*/}}
{{- define "chart.podTemplateLabels" -}}
{{ include "chart.appLabels" . }}
{{- if .Values.teamOwner }}
app.kubernetes.io/teamowner: {{ .Values.teamOwner }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- include "chart.valuesCommonLabels" . }}
{{- end }}

{{/* Common labels for top-level resources (helm.sh/chart before .Values.commonLabels so user keys win) */}}
{{- define "chart.commonLabels" -}}
{{ include "chart.appLabels" . }}
{{- if .Values.teamOwner }}
app.kubernetes.io/teamowner: {{ .Values.teamOwner }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ include "chart.name" . }}
{{- include "chart.valuesCommonLabels" . }}
{{- end }}

{{/* User-supplied .Values.commonLabels */}}
{{- define "chart.valuesCommonLabels" }}
{{- if .Values.commonLabels }}
{{- range $key, $value := .Values.commonLabels }}
{{ $key }}: {{ $value | quote }}
{{- end }}
{{- end }}
{{- end }}

{{/* User-supplied .Values.commonAnnotations */}}
{{- define "chart.valuesCommonAnnotations" }}
{{- if .Values.commonAnnotations }}
{{- range $key, $value := .Values.commonAnnotations }}
{{ $key }}: {{ $value | quote }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Pod template annotations. glueops.dev/chart is constant (chart name, never the version) so the
annotations map is never empty: with an empty map, Argo CD's default client-side diff reports
annotations added outside the chart (kubectl rollout restart, Reloader) as permanent drift.
Skipped when .Values.commonAnnotations sets the same key, so the user's value wins without a duplicate key.
*/}}
{{- define "chart.podTemplateAnnotations" }}
{{- if not (and (kindIs "map" .Values.commonAnnotations) (hasKey .Values.commonAnnotations "glueops.dev/chart")) }}
glueops.dev/chart: {{ .Chart.Name | quote }}
{{- end }}
{{- include "chart.valuesCommonAnnotations" . }}
{{- end }}

{{/* Common annotations for top-level resources */}}
{{- define "chart.commonAnnotations" }}
helm.sh/chart: {{ include "chart.name" . }}
{{- include "chart.valuesCommonAnnotations" . }}
{{- end }}

{{/* Deployment labels */}}
{{- define "chart.deploymentLabels" -}}
{{- end }}

{{/* Deployment annotations */}}
{{- define "chart.deploymentAnnotations" -}}
{{- end }}

{{/*
Renders labels or annotations from either map or list format.
  Map:  {key1: val1, key2: val2}
  List: [{key: key1, value: val1}, {key: key2, value: val2}]
*/}}
{{- define "chart.renderLabels" -}}
{{- if kindIs "slice" . -}}
{{- range . }}
{{ .key }}: {{ .value | quote }}
{{- end }}
{{- else if kindIs "map" . -}}
{{- range $key, $value := . }}
{{ $key }}: {{ $value | quote }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
Workload-level labels or annotations: metadata of the Deployment/StatefulSet object
itself, never the pod template (the pod template takes `<workload>.labels` /
`<workload>.annotations`). Map or list form via chart.renderLabels. Null/absent renders
nothing; any other kind fails with the values path and the workload name.
Validated before rendering (every failure names the values path and the workload):
  - list items must be maps with a non-empty string `key` and a scalar `value`
  - map values must be scalars (string, number, bool)
  - a key must not repeat within the list, nor collide with a key the same object already
    gets from `reserved` (e.g. commonLabels / commonAnnotations / helm.sh/chart), which would
    otherwise render a duplicate YAML key whose winner depends on the parser.
Call with (dict "field" "<values path>" "resource" "<Kind>" "values" <value> "root" $
               "reserved" (list "<template>" ...)); each reserved template renders the keys
the object already carries and must be callable with $.
*/}}
{{- define "chart.workloadMetadata" -}}
{{- $kind := kindOf .values -}}
{{- if or (eq $kind "map") (eq $kind "slice") -}}
{{- $field := .field -}}
{{- $resource := printf "%s %s" .resource (include "app.name" .root) -}}
{{- $reserved := dict -}}
{{- $root := .root -}}
{{- range .reserved -}}
{{- $reserved = merge $reserved (fromYaml (include . $root)) -}}
{{- end -}}
{{- $entries := list -}}
{{- if eq $kind "slice" -}}
{{- range $i, $item := .values -}}
{{- if not (kindIs "map" $item) -}}
{{- fail (printf "%s[%d] must be a map with key and value, got %s, for %s" $field $i (include "chart.valuesKind" $item) $resource) -}}
{{- end -}}
{{- if not (and (hasKey $item "key") (hasKey $item "value")) -}}
{{- fail (printf "%s[%d] must have both key and value, for %s" $field $i $resource) -}}
{{- end -}}
{{- $entries = append $entries (dict "key" $item.key "value" $item.value) -}}
{{- end -}}
{{- else -}}
{{- range $k, $v := .values -}}
{{- $entries = append $entries (dict "key" $k "value" $v) -}}
{{- end -}}
{{- end -}}
{{- $seen := dict -}}
{{- range $entries -}}
{{- if not (and (kindIs "string" .key) (trim .key)) -}}
{{- fail (printf "%s has a key that is not a non-empty string, for %s" $field $resource) -}}
{{- end -}}
{{- if not (has (kindOf .value) (list "string" "bool" "int" "int64" "float64")) -}}
{{- fail (printf "%s value for key %s must be a string, number or bool, got %s, for %s" $field .key (include "chart.valuesKind" .value) $resource) -}}
{{- end -}}
{{- if hasKey $seen .key -}}
{{- fail (printf "%s sets key %s more than once, for %s" $field .key $resource) -}}
{{- end -}}
{{- if hasKey $reserved .key -}}
{{- fail (printf "%s key %s collides with a key this %s already gets (commonLabels/commonAnnotations or a chart-managed key); remove it from one of them" $field .key $resource) -}}
{{- end -}}
{{- $_ := set $seen .key true -}}
{{- end -}}
{{- include "chart.renderLabels" .values -}}
{{- else if ne $kind "invalid" -}}
{{- fail (printf "%s must be a map or a list of {key, value} items, got %s, for %s %s" .field (include "chart.valuesKind" .values) .resource (include "app.name" .root)) -}}
{{- end -}}
{{- end -}}

{{/*
Renders JobSpec fields shared between Job and CronJob.
Accepts a dict with "global" (top-level job/cronJob values) and "job" (per-job values).
Per-job values override global values (specific beats general).

WARNING: If activeDeadlineSeconds is set, Kubernetes will terminate the Job when
the deadline expires, even if backoffLimit retries remain. These two fields interact
and users should understand the implications of setting both.

Integer fields: numeric values. Add new numeric K8s fields to $intFields.
String fields: string values. Add new string K8s fields to $stringFields.
Object fields: structured YAML (maps/lists). Add new K8s fields to $objectFields.
*/}}
{{- define "chart.jobSpec" -}}
{{- $global := .global -}}
{{- $job := .job -}}

{{/* Integer fields — cast with int to handle quoted strings. To add a new numeric K8s field, append here */}}
{{- $intFields := list "parallelism" "completions" "backoffLimit" "ttlSecondsAfterFinished" "activeDeadlineSeconds" -}}

{{- range $field := $intFields }}
{{- if hasKey $job $field }}
{{ $field }}: {{ int (index $job $field) }}
{{- else if hasKey $global $field }}
{{ $field }}: {{ int (index $global $field) }}
{{- end }}
{{- end }}

{{/* String fields — rendered as-is. To add a new string K8s field, append here */}}
{{- $stringFields := list "completionMode" "podReplacementPolicy" -}}

{{- range $field := $stringFields }}
{{- if hasKey $job $field }}
{{ $field }}: {{ index $job $field }}
{{- else if hasKey $global $field }}
{{ $field }}: {{ index $global $field }}
{{- end }}
{{- end }}

{{/* Complex object fields — to add a new structured K8s field, append to this list */}}
{{- $objectFields := list "podFailurePolicy" -}}

{{- range $field := $objectFields }}
{{- if hasKey $job $field }}
{{ $field }}:
  {{- toYaml (index $job $field) | nindent 2 }}
{{- else if hasKey $global $field }}
{{ $field }}:
  {{- toYaml (index $global $field) | nindent 2 }}
{{- end }}
{{- end }}

{{- end -}}

{{/*
Pod-template fields allowed to inherit from cronJob/job global config.
Scoped to imagePullSecrets only (the customer-requested field). Broadening this
allowlist changes pod rendering for existing tenants on upgrade and must be a
deliberate, versioned change — see .ai/patterns.md.
*/}}
{{- define "chart.jobPodGlobals" -}}
{{- toYaml (pick . "imagePullSecrets") -}}
{{- end -}}

{{/*
Whether a cronJob.jobs.<name> or job.jobs.<name> entry should render. .enabled must be boolean when set.
A null .enabled is treated as unset (renders), matching how a null imagePullSecrets is treated as
unset by chart.imagePullSecretName — this keeps `--set cronJob.jobs.<name>.enabled=null`
/ `--set job.jobs.<name>.enabled=null` (Helm's canonical unset idiom) working rather than
failing the render.
*/}}
{{- define "chart.jobEntryEnabled" -}}
{{- $job := .job -}}
{{- $name := .name -}}
{{/* resourceType lets the error name the real values path (cronJob.jobs.<n>.enabled vs
     job.jobs.<n>.enabled), which is otherwise ambiguous when both workloads are enabled. */}}
{{- $path := printf "jobs.%s.enabled" $name -}}
{{- if .resourceType -}}
{{- $path = printf "%s.jobs.%s.enabled" .resourceType $name -}}
{{- end -}}
{{- if and (hasKey $job "enabled") (not (kindIs "invalid" $job.enabled)) -}}
{{- if not (kindIs "bool" $job.enabled) -}}
{{- fail (printf "%s must be a boolean, got %s (value: %v). Use true or false (unquoted)." $path (kindOf $job.enabled) $job.enabled) -}}
{{- end -}}
{{- ternary "true" "false" $job.enabled -}}
{{- else -}}
true
{{- end -}}
{{- end -}}

{{/*
Assert that a set imagePullSecrets value is a string, so that an explicitly-set but
falsey non-string (false, 0, []) is rejected rather than silently treated as "unset".
An unset (null) value and the empty string "" are both allowed through: "" is the
legitimate opt-out signal at every level.
Inputs: .value, .key (the values path, named in the error), .hint (what opting out means
at this level — the caller supplies the wording so the error can name the right scope)
*/}}
{{- define "chart.assertPullSecretKind" -}}
{{- if not (kindIs "invalid" .value) -}}
{{- if not (kindIs "string" .value) -}}
{{- fail (printf "%s must be a string secret name, got %s (value: %v). %s" .key (kindOf .value) .value .hint) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Resolve the Kubernetes imagePullSecrets secret name for a pod template context.
Precedence (highest wins):
  1. cronJob.jobs.<name>.imagePullSecrets / job.jobs.<name>.imagePullSecrets
  2. .imagePullSecrets on the merged workload context (deployment/statefulSet/cronJob/job)
  3. .Root.Values.image.pullSecrets (when .Values.image is a map)
"Set" means present and non-null at that level; a set value wins even when empty. The same
literal means the same thing at every level: "" opts out (render no pull secret, ignoring
anything below), null/absent inherits from the next level down. "" is the ONLY opt-out —
other falsey values (false, 0, []) are rejected as type errors rather than rendered as a
literal secret name.
Per-job lookup uses Values.jobs directly because shallow merge does not reliably override globals.
Every level is kind-checked before the test that selects it, so a set-but-non-string value
fails the render instead of being silently swallowed as "unset" and inheriting from below.
*/}}
{{- define "chart.imagePullSecretName" -}}
{{- $secret := "" -}}
{{- $source := "imagePullSecrets" -}}
{{- $resolved := false -}}
{{- if and .name (or (eq .resourceType "cronJob") (eq .resourceType "job")) -}}
{{- $jobsMap := dict -}}
{{- if eq .resourceType "cronJob" -}}
{{- $jobsMap = .Root.Values.cronJob.jobs -}}
{{- else -}}
{{- $jobsMap = .Root.Values.job.jobs -}}
{{- end -}}
{{- $jobPath := printf "%s.jobs.%s.imagePullSecrets" .resourceType .name -}}
{{- with index $jobsMap .name -}}
{{- if and (hasKey . "imagePullSecrets") (not (kindIs "invalid" .imagePullSecrets)) -}}
{{- include "chart.assertPullSecretKind" (dict "value" .imagePullSecrets "key" $jobPath "hint" "Use a secret name, or \"\" to opt this job out of pull secrets.") -}}
{{- $resolved = true -}}
{{- $secret = .imagePullSecrets -}}
{{- $source = $jobPath -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if not $resolved -}}
{{- $workloadPath := printf "%s.imagePullSecrets" .resourceType -}}
{{- if and (hasKey . "imagePullSecrets") (not (kindIs "invalid" .imagePullSecrets)) -}}
{{- include "chart.assertPullSecretKind" (dict "value" .imagePullSecrets "key" $workloadPath "hint" "Use a secret name, or \"\" to opt this workload out of pull secrets.") -}}
{{- $resolved = true -}}
{{- $secret = .imagePullSecrets -}}
{{- $source = $workloadPath -}}
{{- end -}}
{{- end -}}
{{- if not $resolved -}}
{{- if kindIs "map" .Root.Values.image -}}
{{- if and (hasKey .Root.Values.image "pullSecrets") (not (kindIs "invalid" .Root.Values.image.pullSecrets)) -}}
{{- include "chart.assertPullSecretKind" (dict "value" .Root.Values.image.pullSecrets "key" "image.pullSecrets" "hint" "Use a secret name, or \"\" to render no pull secret.") -}}
{{- $resolved = true -}}
{{- $secret = .Root.Values.image.pullSecrets -}}
{{- $source = "image.pullSecrets" -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{/* Validate every resolved value except the empty-string opt-out. Gating on truthiness
     would let falsey non-null values (false, 0, []) skip the type check and render as a
     literal secret name ("false", "0", "[]"). */}}
{{- if not (and (kindIs "string" $secret) (eq $secret "")) -}}
{{- if not (kindIs "string" $secret) -}}
{{- fail (printf "%s must be a string secret name, got %s (value: %v)" $source (kindOf $secret) $secret) -}}
{{- end -}}
{{- $secret = trim $secret -}}
{{- if eq $secret "" -}}
{{- fail (printf "%s must not be empty or whitespace only" $source) -}}
{{- end -}}
{{- if regexMatch "\\s" $secret -}}
{{- fail (printf "%s must not contain whitespace, got %q" $source $secret) -}}
{{- end -}}
{{- end -}}
{{- $secret -}}
{{- end -}}

{{/*
Build a container image reference with per-resource override and inheritance support.
Inputs: .root (template context), .image (per-resource: string or map), .defaultImage (top-level image map)
Output: registry/repository[:tag] string
Fallback chain (tag): resource image.tag → defaultImage.tag → .root.Values.appVersion → optionally .root.Chart.Version → fail if useChartVersionAsTagFallback=false and all prior sources unset
String form (.image: "reg/repo:tag" or "reg/repo@sha256:...") is returned verbatim for backward compatibility and to allow references that cannot be expressed in map form. Map form supports digest pinning via tag (e.g. tag: "v1@sha256:...").
Notes:
- .image: {} (explicit empty map) is treated as "no override" and inherits from defaultImage, matching the behavior of an unset .image.
- .root.Values.appVersion is consumed by sprig's `default` and is therefore only honored when truthy under Go-template rules; non-string or falsey values (e.g. 0, false) are silently treated as unset. Set appVersion as a string per Helm convention.
- useChartVersionAsTagFallback is only honored under the top-level `image:` map. Setting it on a per-resource `image:` map is rejected with an explicit fail (not silently ignored).
- useChartVersionAsTagFallback accepts a bool, or a string (case-insensitive, surrounding whitespace tolerated): `"true"`, `"True"`, `" FALSE "`, etc. are all valid. Any other string is rejected.
- registry and repository must be strings when present. Non-string scalars (numbers, bools, lists, maps) are rejected with a kind-level error rather than coerced via toString. Surrounding whitespace is trimmed; an interior space (e.g. `repository: "my app"`) is rejected because it produces an invalid image reference.
- tag is permissive on type: truthy non-string scalars (e.g. unquoted YAML numbers like `tag: 5.6`) are coerced via toString. Only falsy non-string scalars (`tag: 0`, `tag: false`, `tag: []`) are rejected, because sprig `default` would silently swallow them and inherit appVersion / chart version. String tags are trimmed of surrounding whitespace at input: `tag: "   "` is sentinel-equivalent to `tag: ""` (treated as unset, falls through to appVersion / Chart.Version). Interior whitespace (e.g. `tag: "v 1"`) is rejected because it produces a malformed image reference.
*/}}
{{- define "chart.imageReference" -}}
{{/* $root must be the helm template root context (typically $ or .Root). Not validated; misuse will surface as a low-level field-not-found error on $root.Values / $root.Chart. */}}
{{- $root := .root }}
{{- $image := .image }}
{{- $defaultImage := .defaultImage }}
{{/*
Validate the helper's own parameter contract: $defaultImage must be a map when set.
A user misconfiguring the top-level value as a scalar (e.g. `--set image=ghcr.io/foo:v1`,
forgetting that string-form overrides belong on per-resource <resource>.image, not the
top-level image map) would otherwise crash deep inside the helper with a low-level
`can't evaluate field registry in type string` error. Fail loudly with an actionable
message at the helper boundary instead.

We must validate kind *before* defaulting to an empty dict, because sprig `default (dict)`
swallows every Go-template-falsey value (false, 0, 0.0, [], "") and would substitute an
empty map — masking the wrong-type input from the kind check below. Only the truly-unset
(nil) case should fall through to the empty-dict default.
*/}}
{{- $defaultImageKind := kindOf $defaultImage }}
{{- if eq $defaultImageKind "invalid" }}
{{- $defaultImage = (dict) }}
{{- else if not (kindIs "map" $defaultImage) }}
{{- fail (printf ".Values.image must be a map (with registry/repository/tag fields), got %s (value: %v). If you intended a per-resource string override, set <resource>.image instead (e.g. deployment.image: \"ghcr.io/foo:v1\")." $defaultImageKind $defaultImage) }}
{{- end }}
{{/*
Dispatch on the *kind* of $image (not its truthiness) so that falsey scalars
(0, false, 0.0, empty list) are rejected loudly instead of being silently
treated as "unset" and inheriting. nil/unset is the only non-string,
non-map value allowed — it explicitly means "inherit from defaultImage".
Reject every other type with an actionable error.
*/}}
{{- $imageKind := kindOf $image }}
{{- if eq $imageKind "string" }}
{{/* String form (.image: "reg/repo:tag") returned verbatim for backward compat. Empty/whitespace string is treated as unset and inherits from defaultImage. */}}
{{- $trimmedImage := trim $image }}
{{- if ne $trimmedImage "" }}
{{- $trimmedImage }}
{{- else if $defaultImage }}
{{- include "chart.imageReference" (dict "root" $root "image" nil "defaultImage" $defaultImage) }}
{{- else }}
{{- fail "image override is empty/whitespace-only and no top-level image map is set to inherit from — set .Values.image.repository or provide a non-empty image override" }}
{{- end }}
{{- else if and (ne $imageKind "map") (ne $imageKind "invalid") }}
{{- fail (printf "image override must be a string (e.g. \"registry/repo:tag\") or a map with registry/repository/tag fields, got unsupported type %s for value: %v" $imageKind $image) }}
{{- else }}
{{/* Reject per-resource useChartVersionAsTagFallback: only the top-level flag is honored. Failing fast prevents users from silently relying on a per-resource setting that has no effect. */}}
{{- if and (kindIs "map" $image) (hasKey $image "useChartVersionAsTagFallback") }}
{{- fail "image.useChartVersionAsTagFallback is only supported under the top-level `image:` map (e.g. `image.useChartVersionAsTagFallback: false`), not per-resource." }}
{{- end }}
{{/*
Reject unknown keys under a per-resource `image:` map. Only registry/repository/tag are
inherited; sibling pod fields (command, args, lifecycle, protocol, ...) live at the
resource root (e.g. `deployment.command`), not under `deployment.image`. Without this
allowlist a typo like `deployment.image.command: [...]` would be silently dropped and
the user would spend hours debugging why their override has no effect. The error names
the field and points at the correct location.
*/}}
{{- if kindIs "map" $image }}
{{- $allowedImageKeys := list "registry" "repository" "tag" "useChartVersionAsTagFallback" }}
{{- range $k, $_ := $image }}
{{- if not (has $k $allowedImageKeys) }}
{{- fail (printf "image.%s is not supported under a per-resource `image:` map (only registry/repository/tag are inherited). To override this field, set it at the resource root (e.g. `<resource>.%s`) instead." $k $k) }}
{{- end }}
{{- end }}
{{- end }}
{{/* Normalize inputs: derive effective registry/repository/tag once */}}
{{- $effectiveImage := dict }}
{{- if and (kindIs "map" $image) $image }}
{{- $effectiveImage = $image }}
{{- else if $defaultImage }}
{{- $effectiveImage = $defaultImage }}
{{- end }}
{{- if $effectiveImage }}
{{/*
Validate raw registry/repository inputs *before* sprig `default` (below) swallows falsey
scalars (0, false, []). Same falsey-non-string silent-coercion class as image.tag: a typo
like `registry: 0` would otherwise be silently dropped and inherit "docker.io", hiding
the bug. Truthy non-string scalars are intentionally NOT rejected here — the post-default
`kindIs "string"` checks below catch those and report them with the actual kind.
Per-resource is checked only when an override is actually present so we don't double-report.
*/}}
{{- if and (kindIs "map" $image) (hasKey $image "registry") }}
{{- $r := get $image "registry" }}
{{- if and (ne (kindOf $r) "invalid") (not (kindIs "string" $r)) (not $r) }}
{{- fail (printf "image.registry (resource) is a falsey non-string value which would be silently swallowed; got %s (value: %v). Quote it or remove it." (kindOf $r) $r) }}
{{- end }}
{{- end }}
{{- if hasKey $defaultImage "registry" }}
{{- $r := get $defaultImage "registry" }}
{{- if and (ne (kindOf $r) "invalid") (not (kindIs "string" $r)) (not $r) }}
{{- fail (printf "image.registry (top-level) is a falsey non-string value which would be silently swallowed; got %s (value: %v). Quote it or remove it." (kindOf $r) $r) }}
{{- end }}
{{- end }}
{{- if and (kindIs "map" $image) (hasKey $image "repository") }}
{{- $r := get $image "repository" }}
{{- if and (ne (kindOf $r) "invalid") (not (kindIs "string" $r)) (not $r) }}
{{- fail (printf "image.repository (resource) is a falsey non-string value which would be silently swallowed; got %s (value: %v). Quote it or remove it." (kindOf $r) $r) }}
{{- end }}
{{- end }}
{{- if hasKey $defaultImage "repository" }}
{{- $r := get $defaultImage "repository" }}
{{- if and (ne (kindOf $r) "invalid") (not (kindIs "string" $r)) (not $r) }}
{{- fail (printf "image.repository (top-level) is a falsey non-string value which would be silently swallowed; got %s (value: %v). Quote it or remove it." (kindOf $r) $r) }}
{{- end }}
{{- end }}
{{- $registry := $effectiveImage.registry | default $defaultImage.registry | default "docker.io" }}
{{- $repository := $effectiveImage.repository | default $defaultImage.repository | default "" }}
{{/* Validate: registry and repository must be strings. Report the *kind* (not the value) so users see what's wrong, not just the literal they typed. */}}
{{- if not (kindIs "string" $registry) }}
{{- fail (printf "image.registry must be a string, got %s (value: %v)" (kindOf $registry) $registry) }}
{{- end }}
{{- if not (kindIs "string" $repository) }}
{{- fail (printf "image.repository must be a string, got %s (value: %v)" (kindOf $repository) $repository) }}
{{- end }}
{{/* Validate: repository is required to form a valid image reference */}}
{{- if not $repository }}
{{- fail "image.repository is required after inheritance (set at top-level image.repository or resource-level image.repository)" }}
{{- end }}
{{/*
Normalize: trim surrounding whitespace from registry/repository. Users routinely paste
registry URLs from web UIs which carry stray spaces; without this, the chart silently
renders an invalid image reference (e.g. `docker.io/  podinfo  :v1`) that K8s rejects far
from the source of the typo. After trimming, reject interior spaces and empty values
because they cannot form a valid OCI image reference.
*/}}
{{- $registry = trim $registry }}
{{- $repository = trim $repository }}
{{- if eq $registry "" }}
{{- fail "image.registry is empty/whitespace-only after trimming; set a non-empty value or omit it to use the docker.io default" }}
{{- end }}
{{- if eq $repository "" }}
{{- fail "image.repository is empty/whitespace-only after trimming; set a non-empty value" }}
{{- end }}
{{- if regexMatch "\\s" $registry }}
{{- fail (printf "image.registry must not contain interior whitespace, got %q" $registry) }}
{{- end }}
{{- if regexMatch "\\s" $repository }}
{{- fail (printf "image.repository must not contain interior whitespace, got %q" $repository) }}
{{- end }}
{{/* Validate: digests in repository are not supported in map mode — use string form instead */}}
{{- if contains "@" $repository }}
{{- fail "image.repository must not contain a digest in map form — use a full image string (e.g. deployment.image: \"registry/repo@sha256:...\")" }}
{{- end }}
{{/*
Validate raw tag inputs *before* sprig `default` (below) swallows falsey values.
Two rejection classes:
  1. Falsy non-string scalars (`tag: 0`, `tag: false`, `tag: []`): silently treated as
     unset by sprig `default` and would inherit appVersion / chart version, hiding the
     user's typo.
  2. Truthy non-scalar / bool values (`tag: ["v1"]`, `tag: {k: v}`, `tag: true`):
     toString-coerce to garbage like `[v1]` / `map[k:v]` (kubelet rejects) or to `true`
     which is almost always a YAML 1.1 unquoted-bool typo for the string "true".
String and numeric scalars (int / float64) are permitted; numerics round-trip cleanly
through toString (e.g. `tag: 5.6` → `"5.6"`). Empty string is permitted because it is
the documented "unset" sentinel.
Per-resource is checked only when an override is actually present so we don't double-report.
*/}}
{{- $rejectedTagKinds := list "slice" "map" "bool" }}
{{- if and (kindIs "map" $image) (hasKey $image "tag") }}
{{- $resourceTag := get $image "tag" }}
{{- $resourceTagKind := kindOf $resourceTag }}
{{- if and (ne $resourceTagKind "invalid") (not (kindIs "string" $resourceTag)) (not $resourceTag) }}
{{- fail (printf "image.tag (resource) is a falsey non-string value which would be silently treated as unset; got %s (value: %v). Quote the tag or remove it." $resourceTagKind $resourceTag) }}
{{- end }}
{{- if has $resourceTagKind $rejectedTagKinds }}
{{- fail (printf "image.tag (resource) must be a string or numeric scalar, got %s (value: %v). Quote the tag (e.g. tag: \"v1\") — list/map/bool tags would render as a malformed image reference." $resourceTagKind $resourceTag) }}
{{- end }}
{{- end }}
{{- if hasKey $defaultImage "tag" }}
{{- $topTag := get $defaultImage "tag" }}
{{- $topTagKind := kindOf $topTag }}
{{- if and (ne $topTagKind "invalid") (not (kindIs "string" $topTag)) (not $topTag) }}
{{- fail (printf "image.tag (top-level) is a falsey non-string value which would be silently treated as unset; got %s (value: %v). Quote the tag or remove it." $topTagKind $topTag) }}
{{- end }}
{{- if has $topTagKind $rejectedTagKinds }}
{{- fail (printf "image.tag (top-level) must be a string or numeric scalar, got %s (value: %v). Quote the tag (e.g. tag: \"v1\") — list/map/bool tags would render as a malformed image reference." $topTagKind $topTag) }}
{{- end }}
{{- end }}
{{/*
Resolve the effective tag from the documented chain (resource → top-level → appVersion →
Chart.Version when fallback enabled). String tags are trimmed at input so a whitespace-only
value (`tag: "   "`) is treated identically to the documented `tag: ""` sentinel and falls
through the chain instead of shadowing appVersion. appVersion and Chart.Version are also
trimmed at input for the same reason — a stray-space `appVersion` would otherwise be blamed
on image.tag by the final-stage whitespace rejection. Truthy numeric scalars (e.g.
`tag: 5.6`) are passed through unchanged — toString below handles coercion before rendering.
Slice/map/bool tags are already rejected upstream; they cannot reach this point.
*/}}
{{- $resourceTagSrc := "" }}
{{- if and (kindIs "map" $image) (hasKey $image "tag") }}
{{- $rt := get $image "tag" }}
{{- if kindIs "string" $rt }}
{{- $resourceTagSrc = (trim $rt) }}
{{- else }}
{{- $resourceTagSrc = $rt }}
{{- end }}
{{- end }}
{{- $topTagSrc := "" }}
{{- if hasKey $defaultImage "tag" }}
{{- $tt := get $defaultImage "tag" }}
{{- if kindIs "string" $tt }}
{{- $topTagSrc = (trim $tt) }}
{{- else }}
{{- $topTagSrc = $tt }}
{{- end }}
{{- end }}
{{- $appVersionSrc := "" }}
{{- if hasKey $root.Values "appVersion" }}
{{- $av := $root.Values.appVersion }}
{{- if kindIs "string" $av }}
{{- $appVersionSrc = (trim $av) }}
{{- if and (ne $appVersionSrc "") (regexMatch "\\s" $appVersionSrc) }}
{{- fail (printf ".Values.appVersion must not contain interior whitespace, got %q" $av) }}
{{- end }}
{{- else }}
{{- $appVersionSrc = $av }}
{{- end }}
{{- end }}
{{- $tag := $resourceTagSrc | default $topTagSrc | default $appVersionSrc | default "" }}
{{- $useChartVersionFallback := true }}
{{- if and (hasKey $root.Values "image") (kindIs "map" $root.Values.image) (hasKey $root.Values.image "useChartVersionAsTagFallback") }}
{{- $rawUseChartVersionFallback := $root.Values.image.useChartVersionAsTagFallback }}
{{- if kindIs "bool" $rawUseChartVersionFallback }}
{{- $useChartVersionFallback = $rawUseChartVersionFallback }}
{{- else if kindIs "string" $rawUseChartVersionFallback }}
{{- $normalizedUseChartVersionFallback := (lower (trim $rawUseChartVersionFallback)) }}
{{- if eq $normalizedUseChartVersionFallback "false" }}
{{- $useChartVersionFallback = false }}
{{- else if eq $normalizedUseChartVersionFallback "true" }}
{{- $useChartVersionFallback = true }}
{{- else }}
{{- fail (printf "image.useChartVersionAsTagFallback must be 'true' or 'false' (or omitted for default), got: %q" $rawUseChartVersionFallback) }}
{{- end }}
{{- else }}
{{- fail (printf "image.useChartVersionAsTagFallback must be a bool or string ('true'/'false'), got %s (value: %v)" (kindOf $rawUseChartVersionFallback) $rawUseChartVersionFallback) }}
{{- end }}
{{- end }}
{{- if and (not $tag) $useChartVersionFallback }}
{{- $cv := ($root.Chart.Version | default "") }}
{{- if kindIs "string" $cv }}
{{- $cvTrimmed := trim $cv }}
{{- if and (ne $cvTrimmed "") (regexMatch "\\s" $cvTrimmed) }}
{{- fail (printf ".Chart.Version must not contain interior whitespace, got %q" $cv) }}
{{- end }}
{{- $tag = $cvTrimmed }}
{{- else }}
{{- $tag = $cv }}
{{- end }}
{{- end }}
{{- if and (not $tag) (not $useChartVersionFallback) }}
{{- fail (printf "image.tag and appVersion are both unset, and image.useChartVersionAsTagFallback is false. Chart rendering is blocked to prevent an untagged image reference (%s/%s), which is non-deterministic and unsafe. Set image.tag or appVersion explicitly, or set image.useChartVersionAsTagFallback to true." $registry $repository) }}
{{- end }}
{{/*
Final-stage tag normalization: truthy non-string scalars (e.g. `tag: 5.6`) are permitted
upstream and need toString; interior whitespace (only reachable from non-string toString
or a Chart.Version that contains spaces) is rejected because it produces a malformed OCI
reference. Surrounding whitespace is already trimmed at input for string sources.
*/}}
{{- if $tag }}
{{- $tagStr := toString $tag }}
{{- if regexMatch "\\s" $tagStr }}
{{- fail (printf "image.tag must not contain whitespace, got %q" $tagStr) }}
{{- end }}
{{- $tag = $tagStr }}
{{- end }}
{{- $imageRef := printf "%s/%s" $registry $repository }}
{{- if $tag }}
{{- printf "%s:%s" $imageRef $tag }}
{{- else }}
{{- $imageRef }}
{{- end }}
{{- else }}
{{- fail "chart.imageReference: could not resolve image — set image.repository at the top level or per resource" }}
{{- end }}
{{- end -}}
{{- end -}}

{{/*
Kind of a value in the vocabulary of a values-file author: YAML has one number
type, so Go's float64/int64/int all report as "number", and slice as "list".
The exact Go kind also varies by input path (-f gives float64 where --set gives
int64), so leaking it would make the same mistake read differently per path.
*/}}
{{- define "chart.valuesKind" -}}
{{- kindOf . | replace "slice" "list" | replace "float64" "number" | replace "int64" "number" | replace "int" "number" | replace "invalid" "null" -}}
{{- end -}}

{{/*
Render command/args items as JSON strings so YAML cannot retype them (gotcha 13).
toRawJson: toYaml swallows marshal errors, toJson HTML-escapes. Integral floats go
through int64 to avoid "1e+07". Null, map and list items and a non-list value fail
with the values path. Call with (dict "field" "<values path>" "items" <list>).
*/}}
{{- define "chart.containerStringList" -}}
{{- $field := .field }}
{{- if not (kindIs "slice" .items) }}
{{- fail (printf "%s: must be a list of strings (got %s)" $field (include "chart.valuesKind" .items)) }}
{{- end }}
{{- range .items }}
{{- if or (kindIs "invalid" .) (kindIs "map" .) (kindIs "slice" .) }}
{{- fail (printf "%s: every item must be a string (got %s) - quote the item in your values file; null, map and list items are not supported" $field (include "chart.valuesKind" .)) }}
{{- end }}
{{- $s := toString . }}
{{- if and (kindIs "float64" .) (eq (float64 (int64 .)) .) }}
{{- $s = toString (int64 .) }}
{{- end }}
- {{ toRawJson $s }}
{{- end }}
{{- end -}}
