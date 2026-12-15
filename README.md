# app

![Version: 0.19.0](https://img.shields.io/badge/Version-0.19.0-informational?style=flat-square)

A Helm chart template for applications

## ConfigMaps: data vs dataMap

`configMap.configs` creates one ConfigMap per entry, named `<appName>-<nameSuffix>`.
Each config sets exactly one of two forms:

|  | `data` | `dataMap` |
|---|---|---|
| Shape | one multiline string | key/value map of flat scalars |
| Helm templating (`tpl`) | yes | no — values render literally |
| Override across values files | replaced as a whole | keys merge individually |
| Delete a key from an overlay | not possible | set the key to `null` |

Use `dataMap` for per-environment overrides: an env overlay changes one key while the
base file keeps the rest. Setting a whole config to `null` in an overlay removes that
ConfigMap. Null-deletion works when all values files are passed together (as ArgoCD
does); it does **not** work through `helm upgrade --reuse-values`, which silently keeps
the old key.

### Quote anything YAML could type

Helm parses values files as YAML 1.1 *before* the chart can validate anything, so
unquoted boolean words (`y`, `n`, `yes`, `no`, `true`, `false`, `on`, `off` — any case)
and numbers are coerced silently: `on: x` becomes the key `"true"`; `no:` and `off:`
both collapse to `"false"` and one value is lost; `1.10` becomes `"1.1"`; `0755`
becomes `"493"`. When in doubt, quote both key and value. The comment block under
`configMap.configs` in values.yaml lists every coercion.

The chart enforces the key side of this rule: a `dataMap` key arriving as literal
`true` or `false` fails the render, because it is almost always a coerced unquoted
boolean and the `no:`/`off:` collision silently loses a value. Keys genuinely named
`true`/`false` are not supported (post-parse they are indistinguishable from the
accident). Value coercion (`1.10` → `"1.1"`) cannot be detected after parsing —
quoting is the only protection there.

### Migrating a config from data to dataMap

**Pre-flight: search the `data` string for `{{` before converting.** `data` is
rendered through `tpl`, `dataMap` is not — a converted `{{ .Values.appName }}`
renders as literal braces and ships to the app with no error at any layer (`helm
template` and `helm lint` both exit 0). Keep templated configs on `data`.

If only some keys are templated, split them into a second config — each config renders
its own ConfigMap, so the templated keys stay on `data` while the rest gain per-key
merging. The cost: the second ConfigMap has a **different name** (`<appName>-<suffix>`),
so every `volumeMounts`, `envFrom` and `envConfigMaps` reference to the original must be
updated to list both names.

Mixing the two forms for one config is an error in both directions, so migrate one
config across the base file **and every environment overlay in the same commit**:

```yaml
# BEFORE
# --- base-values.yaml
configMap:
  configs:
    app:
      data: |-
        API_PORT: "8080"
        LOG_LEVEL: info
# --- values-<env>.yaml
configMap:
  configs:
    app:
      data: |-
        API_PORT: "8080"
        LOG_LEVEL: debug
```

```yaml
# AFTER
# --- base-values.yaml
configMap:
  configs:
    app:
      dataMap:
        API_PORT: "8080"
        LOG_LEVEL: info
# --- values-<env>.yaml
configMap:
  configs:
    app:
      dataMap:
        LOG_LEVEL: debug   # only the override
```

Other guardrails, all failing at template time with an error naming the config:
values must be flat scalars (string/number/bool), keys must match `[-._a-zA-Z0-9]+`,
the rendered name must be a valid RFC 1123 subdomain, and content is text-only
(`binaryData` is not supported). The apiserver's 1 MiB per-ConfigMap limit still
applies and is not checked at template time — an oversized ConfigMap renders clean and
fails on apply.

Changing a `dataMap` key does **not** restart pods: no template emits a config
checksum annotation, so config consumed through `envFrom`/`envConfigMaps` stays stale
until the next restart, and deleting a key that is still referenced surfaces as
`CreateContainerConfigError` only when a container next starts. Roll the workload
yourself after a config-only change.

### Upgrading from 0.14.x

`configMap.configs` is validated at template time from 0.15.0 onwards. Shapes that
previously rendered (or rendered *wrongly*) now fail the render with an error naming
the config, so a bad config stops the sync instead of shipping. Check for these before
upgrading:

- A config that sets both `data` and `dataMap` — previously the stray `dataMap` was
  ignored, now it is a hard error. Grep your values files for configs carrying both.
- A config that sets neither, or sets `data` to a non-string (map/list/number), or
  `configs` itself to something other than a map — these failed before too, but with
  different (Go-internal) error text, so any tooling grepping for the old strings needs
  updating.
- A `nameSuffix` whose rendered ConfigMap name (`<appName>-<suffix>`) is not a valid
  RFC 1123 subdomain — previously accepted at template time and rejected at apply time.

Existing string `data` configs are otherwise unaffected and render byte-identically to
0.14.x. New in 0.15.0: the `dataMap` form, per-key merging across values files, and
`null`-deletion of individual keys.

## Upgrading from 0.16.x

From 0.17.0, pod templates (Deployment, StatefulSet, Job and CronJob
`spec.template.metadata`) no longer carry the `helm.sh/chart` label and annotation.
Top-level resources still do. The value is `<chart>-<version>`, so it changed every pod
template on every chart release: all Deployments and StatefulSets rolled on each chart
bump, and existing Jobs failed with `spec.template: field is immutable`.

Removing it changes every pod template once. Before upgrading, check:

- **One rollout.** Every Deployment and StatefulSet rolls once; apps show `Progressing`
  until it finishes. Single-replica StatefulSets are briefly unavailable. Single-replica
  Deployments stay available with the default `RollingUpdate` strategy (the chart renders
  `maxSurge: 100%` / `maxUnavailable: 0`), provided they have readiness probes. Roll out
  to tenants in stages, canary first (e.g. ApplicationSet progressive sync, or pause
  auto-sync).
- **Existing Jobs.** A Job that has started or finished fails this one upgrade with
  `spec.template: field is immutable`. Suspended, never-started Jobs, Jobs already
  removed by `ttlSecondsAfterFinished`, and Argo CD hook Jobs are unaffected.
  - Argo CD (default client-side diff): the sync reports `Failed`, the other resources
    still apply, and auto-sync retries until fixed.
  - Argo CD with ServerSideDiff (including `ServerSideApply=true` setups using it): sync
    status shows `Unknown` ("Failed to compare desired state to live state") and
    **nothing** syncs, including the Deployment, until the Job is gone.
  - Plain `helm upgrade`: the release is left `failed`, with the other resources applied.

  **Fix: delete those Jobs.** They are recreated and run again, so make sure that is
  safe (e.g. an idempotent migration). `Replace=true` alone does not work. With Argo CD's
  default client-side diff only, you can instead set
  `argocd.argoproj.io/sync-options: Replace=true,Force=true` through `job.annotations`
  (rendered only on the Job's own metadata), never app-wide (app-wide
  `Replace=true,Force=true` recreates every resource: an outage). It has no effect with
  ServerSideDiff, and it deletes and re-runs the Job on every sync that changes it, so
  remove it after the upgrade. Do not use `job.jobs.<name>.annotations` for this: those are
  also rendered on the pod template, so removing them later changes `spec.template`
  again.
- **Anything using the pod's `helm.sh/chart` label.** Pods, ReplicaSets and
  ControllerRevisions lose it. Switch to `app.kubernetes.io/name` /
  `app.kubernetes.io/instance` in NetworkPolicies, PodMonitors, `kubectl -l`, kube-state-metrics
  `kube_pod_labels{label_helm_sh_chart}` (when allowlisted), and Prometheus / Alloy /
  Pyroscope `labelmap` rules over pod labels. Datadog: the KSM core check derives a
  `helm_chart` tag from this label, so `kubernetes_state.pod.*`, `kubernetes_state.container.*`
  and ReplicaSet metrics lose `helm_chart` (Deployment / StatefulSet / Job / CronJob
  metrics and the Datadog Helm check keep it). Move monitors to `kube_app_name` /
  `kube_app_instance` or `kube_deployment` / `kube_stateful_set`.
- **New pod annotation `glueops.dev/chart: app`.** Constant (chart name, never the
  version). It keeps the pod-template annotations non-empty: with an empty map, Argo CD's
  default diff reports annotations added outside the chart (`kubectl rollout restart`,
  Argo CD "Restart", Stakater Reloader) as permanently `OutOfSync`. A `commonAnnotations`
  entry with the same key overrides it.
- **Custom resources.** Pod templates you write in `customResources` /
  `customResourcesMap` that include `chart.commonLabels` / `chart.commonAnnotations`
  still get `helm.sh/chart`. Use `chart.podTemplateLabels` / `chart.podTemplateAnnotations`
  there.

After this upgrade, chart-only version bumps no longer restart pods, provided:

- `appVersion` is set to a non-empty value and never changed after install. Empty, it
  falls back to the chart version in `app.kubernetes.io/version`, which is also part of
  the immutable selectors.
- The image tag does not come from the chart version. The tag resolves `image.tag` →
  `appVersion` → chart version (with `image.useChartVersionAsTagFallback: true`, the
  default), so set `image.tag` or a non-empty `appVersion`.

## Upgrading from 0.17.x

From 0.18.0, every container `command` and `args` item (`image.command`, `image.args`
and the per-workload `deployment.command`, `job.jobs.<name>.args`, ...) is rendered as
a JSON string instead of a bare YAML scalar. 0.17.x handed the raw text to YAML, so a
valid values file could produce a broken or different pod spec: an item containing `: `
became a map (or failed the render), ` #` started a comment and truncated the item,
`yes`/`true`/`8080` became a boolean or number the API server rejects, a leading `*`,
`&`, `[`, `{` or `- ` broke the render, and multi-line block scalars did not render.

### What changes on upgrade

The rendered text of every pod template that sets `command` or `args` changes (`- -c`
becomes `- "-c"`), but items that were already plain, correctly quoted strings parse to
the same value, and Kubernetes compares the parsed object. For those workloads nothing
rolls: rendering every bundled example and tenant fixture with 0.17.1 and 0.18.0
produced no parsed difference.

The pod spec does change, and the workload rolls once (a started Job fails that one sync
with `spec.template: field is immutable`; see "Existing Jobs" under *Upgrading from
0.16.x*), only for items that 0.17.x altered or rejected:

| Item in values | 0.17.x gave the container | 0.18.0 gives the container |
|---|---|---|
| `'"echo a: b"'` (a second pair of quotes inside the value, the usual workaround for the `: ` failure) | `echo a: b` | `"echo a: b"`, quotes included |
| `echo hi #note` | `echo hi` | `echo hi #note` |
| `"#not-a-comment"` | an empty string | `#not-a-comment` |
| `"  padded  "` | `padded` | `  padded  ` |
| `~` / `null` item | an empty string | render error naming the field |
| a map item (`- a: b`) | the Go text `map[a:b]` | render error naming the field |
| `args`/`command` written as a map (`args: {a: --x}`, so overlays merge keys) | the map's values, sorted by key | render error naming the field |
| `echo a: b`, `"yes"`, `"8080"`, `*x`, `&x`, `[x]`, `{x}`, `- x`, a `\|` or `>` block | render error, or a value the API server rejects | the exact string |
| a list item, or `args` set to a plain string | API-server rejection or render error | render error naming the field |

Every row down to the two map rows could be running today; the last two never deployed.
The first row is the one to look for: tenants who hit the `: ` failure were told to wrap the
item in a second pair of quotes, and that command now receives the quotes and breaks. An
empty-string item (`""`) was delivered as an empty string before and still is.

### Pre-flight

**Nothing moves on release.** Every captain pins this chart's version in its ApplicationSets, so
publishing 0.18.0 changes nothing until an environment's `targetRevision` is bumped. Right before
that bump, the operator runs `app-chart-preflight` (or `captain_utils` → `app_chart_preflight`) in
the captain codespace, with that captain's kube context. It is a script shipped with the
[GlueOps codespace](https://github.com/GlueOps/codespaces):

```
app-chart-preflight --target 0.18.0                              # every ApplicationSet that uses the chart
app-chart-preflight --target v0.18.0 --appset nonprod-application-set
```

The target is `0.18.0` when the ApplicationSet sources the chart from helm.gpkg.io or OCI, and
`v0.18.0` or a branch when it sources the chart's git repository. The command renders every tenant
Application at that revision through the cluster's own Argo CD, so no tenant repository is read. It
prints, per ApplicationSet, `ok` (safe to bump), `diff` (pod templates change: the app, container,
old and new `command`/`args` item, the tenant's values files and the pod-template diff), `error` (the
target fails to render, for example a `null` or map item) or `unknown` (no verdict). It exits `0`
only when every checked set is `ok`.

Bump an ApplicationSet only when its status is `ok`. A `diff` or `error` goes back to the tenant
with the reported items and the table above, and a second run confirms the fix.

### Still true after 0.18.0

Helm reads the values file as YAML 1.1 before the chart runs (see *Quote anything YAML
could type*), so quote `yes`, `on`, `1.10`, `0755` and integers above 2^53. For a one-off
command, add a `job.jobs.<name>` entry with a new name per run and no
`ttlSecondsAfterFinished` rather than editing an existing Job's `command`, which fails with
`field is immutable`.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| appEnv | string | `"dev"` | Environment of the application |
| appVersion | string | `"0.0.1"` | Version of the application |
| commonAnnotations | string | `nil` | Common annotations for all Kubernetes objects |
| commonLabels | string | `nil` | Common labels for all Kubernetes objects |
| configMap | object | `{"annotations":null,"configs":null,"enabled":false,"labels":null}` | ConfigMap configuration |
| configMap.annotations | string | `nil` | Annotations for the ConfigMap |
| configMap.configs | map | `nil` | ConfigMaps to create, keyed by name suffix (`<appName>-<suffix>`). Each config sets exactly one of `data` (multiline string, rendered with `tpl`, replaced as a whole on override) or `dataMap` (key/value map rendered literally; keys merge individually across layered values files - use it for per-environment overrides that don't wipe the base, and delete keys or whole configs by setting them `null`). HARD RULE: quote every `dataMap` key and value that is numeric or one of YAML's boolean words (`y`/`n`/`yes`/`no`/`true`/`false`/`on`/`off`, any case) - YAML 1.1 coerces them before the chart can see them (`on:` silently becomes the key "true"). Full semantics, the complete coercion list, and the data->dataMap migration guide: see the "ConfigMaps: data vs dataMap" section of this README and the comments under `configs` in values.yaml. Text content only (`binaryData` is not supported). |
| configMap.enabled | bool | `false` | Whether to create a ConfigMap |
| configMap.labels | string | `nil` | Labels for the ConfigMap |
| cronJob | object | `{"enabled":false,"imagePullSecrets":null,"jobs":null}` | CronJob configuration |
| cronJob.enabled | bool | `false` | Whether to create a CronJob |
| cronJob.imagePullSecrets | string | `nil` | Registry pull secret for all CronJob pods (per-job `imagePullSecrets` overrides). `null` (default) inherits `image.pullSecrets`; `""` opts all CronJob pods out of pull secrets. Example: imagePullSecrets: my-registry-cred |
| cronJob.jobs | string | `nil` | List of jobs to run |
| customResources | string | `nil` | CustomResources configuration |
| customResourcesMap | string | `nil` | Custom resource configuration via a map |
| deployment | object | `{"affinity":{},"annotations":null,"containerPorts":null,"containerSecurityContext":null,"enabled":false,"envConfigMaps":null,"envMap":null,"envSecrets":null,"envVariables":null,"hostAliases":null,"imagePullSecrets":null,"initContainers":null,"labels":null,"lifecycle":null,"livenessProbe":null,"matchLabels":null,"nodeSelector":null,"readinessProbe":null,"replicas":1,"resources":{},"securityContext":null,"serviceAccount":{"enabled":false},"sidecar":null,"startupProbe":{},"strategy":"RollingUpdate","tolerations":null,"topologySpreadConstraints":null,"volumeMounts":null,"volumes":null,"workloadAnnotations":null,"workloadLabels":null}` | Deployment configuration |
| deployment.affinity | object | `{}` | Affinity rules for scheduling the pods |
| deployment.annotations | string | `nil` | Annotations for the Deployment's pod template (`spec.template.metadata.annotations`), e.g. Prometheus scrape or sidecar-injection settings. Changing them rolls the pods. For the Deployment object itself use `workloadAnnotations`. |
| deployment.containerPorts | string | `nil` | Additional container ports |
| deployment.containerSecurityContext | string | `nil` | Security context for the container |
| deployment.enabled | bool | `false` | Whether to create a Deployment |
| deployment.envConfigMaps | string | `nil` | List of ConfigMap environment variables variable   - name of env variable inside container configMapName - name of kubernetes ConfigMap object configMapKey  - name of the key in ConfigMap object which holds the value |
| deployment.envMap | string | `nil` | Map of environment variables |
| deployment.envSecrets | string | `nil` | List of secret environment variables variable   - name of env variable inside container secretName - name of kubernetes secret object secretKey  - name of the key in secret object which holds the value |
| deployment.envVariables | string | `nil` | List of environment variables |
| deployment.hostAliases | string | `nil` | Host aliases for the pods |
| deployment.imagePullSecrets | string | `nil` | Registry pull secret for this Deployment (overrides `image.pullSecrets`). `null` (default) inherits `image.pullSecrets`; `""` opts this Deployment out of pull secrets. Example: imagePullSecrets: my-registry-cred |
| deployment.initContainers | string | `nil` | Init containers configuration |
| deployment.labels | string | `nil` | Labels for the Deployment's pod template (`spec.template.metadata.labels`). For the Deployment object itself use `workloadLabels`. |
| deployment.lifecycle | string | `nil` | Lifecycle hooks |
| deployment.livenessProbe | string | `nil` | Liveness probe configuration |
| deployment.matchLabels | string | `nil` | Match labels for the StatefulSet |
| deployment.nodeSelector | string | `nil` | Node selector for scheduling the pods |
| deployment.readinessProbe | string | `nil` | Readiness probe configuration |
| deployment.replicas | int | `1` | Number of replicas (ignored if .keda.enabled is true) |
| deployment.resources | object | `{}` | Resource requests and limits |
| deployment.securityContext | string | `nil` | Security context for the Deployment |
| deployment.serviceAccount | object | `{"enabled":false}` | Service account configuration |
| deployment.serviceAccount.enabled | bool | `false` | Whether to use the service account for deployment |
| deployment.sidecar | string | `nil` | Sidecar containers configuration |
| deployment.startupProbe | object | `{}` | Startup probe configuration |
| deployment.strategy | string | `"RollingUpdate"` | Deployment strategy |
| deployment.tolerations | string | `nil` | Tolerations for scheduling the pods |
| deployment.topologySpreadConstraints | string | `nil` | Topology spread constraints for scheduling the pods |
| deployment.volumeMounts | string | `nil` | Volume mounts for the container |
| deployment.volumes | string | `nil` | Volumes for the pod |
| deployment.workloadAnnotations | string | `nil` | Annotations for the Deployment object itself (`metadata.annotations`), never the pod template, so setting them does not roll the pods. Map, or a list of `{key, value}` items. Values must be strings, numbers or bools; a key that `commonAnnotations` or the chart already sets fails the render (it would be a duplicate YAML key). Example: `reloader.stakater.com/auto: "true"` lets Stakater Reloader restart this Deployment (and nothing else in the release) when a referenced ConfigMap or Secret changes. |
| deployment.workloadLabels | string | `nil` | Labels for the Deployment object itself (`metadata.labels`), never the pod template or the selector. Map, or a list of `{key, value}` items. Values must be strings, numbers or bools; a key that `commonLabels` or the chart already sets (e.g. `app.kubernetes.io/name`) fails the render (it would be a duplicate YAML key). |
| externalSecret | object | `{"enabled":false,"refreshInterval":"2s","secretStore":{"name":"vault-backend"},"secrets":null}` | External Secret configuration |
| externalSecret.enabled | bool | `false` | Whether to create an External Secret |
| externalSecret.refreshInterval | string | `"2s"` | RefreshInterval is the amount of time before the values reading again from the SecretStore provider |
| externalSecret.secretStore | object | `{"name":"vault-backend"}` | Global SecretStore for all ExternalSecrets |
| externalSecret.secrets | string | `nil` | Data for the External Secret |
| image | object | `{"args":null,"command":null,"port":8080,"pullSecrets":null,"registry":"docker.io","repository":"nginx","tag":"1.31.9@sha256:08f354a3b44c422021a5c0f5efb3e27f8f90236b5447d3bac4053f5f50ab6760","useChartVersionAsTagFallback":true}` | Docker image configuration |
| image.args | list | `nil` | Container `args` for every workload container; overrides the per-workload `args` when set. Same rules as `command`. |
| image.command | list | `nil` | Container entrypoint (`command`) for every workload container; when set it overrides the per-workload `command` (`deployment.command`, `job.jobs.<name>.command`, ...). Items are rendered as JSON strings and reach the container verbatim (README, "Upgrading from 0.17.x"). Items must be strings: numbers and booleans are stringified; a `null`, map or list item, or a map instead of a list, fails the render with the values path. Helm still reads the values file as YAML 1.1 first, so quote `yes`/`on`/`1.10` and integers above 2^53. |
| image.port | int | `8080` | Port the application will listen on (>1024) |
| image.pullSecrets | string | `nil` | Registry pull secret name inherited by all pod templates (Deployment, StatefulSet, Job, CronJob). Resolution order (highest first): per-job `imagePullSecrets` -> workload `imagePullSecrets`   -> `image.pullSecrets`. The first level that is set (present and non-null) wins, even if empty. At every level `""` means the same thing: render no pull secret, ignoring lower levels.   `null` (the default) means unset: inherit from the next level down. NOTE: the top-level key here is `pullSecrets`, but every workload/per-job override key is   `imagePullSecrets` (not `pullSecrets`). Using `pullSecrets` on a workload is a silent no-op. Example: pullSecrets: my-registry-cred |
| image.registry | string | `"docker.io"` | Docker registry |
| image.repository | string | `"nginx"` | Docker image repository |
| image.tag | string | `"1.31.9@sha256:08f354a3b44c422021a5c0f5efb3e27f8f90236b5447d3bac4053f5f50ab6760"` | Docker image tag |
| image.useChartVersionAsTagFallback | bool | `true` | Keep .Chart.Version as final tag fallback when image.tag and appVersion are unset. WARNING: setting this to false causes chart rendering to fail if image.tag and appVersion are both unset. You must provide an explicit tag or appVersion when disabling this fallback. |
| ingress | object | `{"annotations":null,"enabled":false,"entries":null,"ingressClassName":null,"tls":null}` | Ingress configuration |
| ingress.annotations | string | `nil` | Annotations for the Ingress |
| ingress.enabled | bool | `false` | Whether to create an Ingress |
| ingress.entries | string | `nil` | Entries for the Ingress. Each entry renders one Ingress and may override `ingressClassName` and `tls`. |
| ingress.ingressClassName | string | `nil` | Default `spec.ingressClassName` for every entry below. An entry can override it with its own `ingressClassName`. Leave unset to omit the field. |
| ingress.tls | list | `nil` | Default `spec.tls` for every entry below. An entry overrides it by setting its own `tls` to a list; `tls: []` serves that entry without TLS, while a null or absent `tls` inherits this value. Hosts and secret names are rendered with `tpl`. |
| job | object | `{"enabled":false,"imagePullSecrets":null,"jobs":null}` | Job configuration |
| job.enabled | bool | `false` | Whether to create a Job |
| job.imagePullSecrets | string | `nil` | Registry pull secret for all Job pods (per-job `imagePullSecrets` overrides). `null` (default) inherits `image.pullSecrets`; `""` opts all Job pods out of pull secrets. Example: imagePullSecrets: my-registry-cred |
| job.jobs | string | `nil` | List of jobs to run |
| keda | object | `{"enabled":false,"scaledObject":{"enabled":false,"spec":{"triggers":[],"triggersMap":{}}},"triggerAuthentication":null}` | Keda configuration |
| keda.enabled | bool | `false` | Whether to enable Keda |
| keda.scaledObject | object | `{"enabled":false,"spec":{"triggers":[],"triggersMap":{}}}` | NOTE: String values that look like numbers or booleans (e.g. pollingInterval: "30") will be rendered as their native type in the final manifest. |
| keda.scaledObject.spec.triggersMap | object | `{}` | TriggersMap spec |
| keda.triggerAuthentication | string | `nil` | TriggerAuthentication spec |
| namespaceOverride | string | `nil` | Override the default namespace |
| persistentVolumeClaim | object | `{"annotations":null,"enabled":false,"labels":null}` | persistentVolumeClaim configuration |
| persistentVolumeClaim.annotations | string | `nil` | Annotations for the persistentVolumeClaim |
| persistentVolumeClaim.enabled | bool | `false` | Whether to create a persistentVolumeClaim |
| persistentVolumeClaim.labels | string | `nil` | Labels for the persistentVolumeClaim |
| podDisruptionBudget | object | `{"enabled":false,"minAvailable":1}` | Pod Disruption Budget configuration |
| podDisruptionBudget.enabled | bool | `false` | Whether to create a Pod Disruption Budget |
| podDisruptionBudget.minAvailable | int | `1` | Minimum number of pods that must be available |
| secret | object | `{"annotations":null,"enabled":false,"labels":null,"secrets":null}` | Secret configuration |
| secret.annotations | string | `nil` | Annotations for the Secret |
| secret.enabled | bool | `false` | Whether to create a Secret |
| secret.labels | string | `nil` | Labels for the Secret |
| secret.secrets | string | `nil` | Data for the Secret |
| service | object | `{"annotations":null,"enabled":false,"labels":null,"ports":null,"type":"ClusterIP"}` | Service configuration |
| service.annotations | string | `nil` | Annotations for the Service |
| service.enabled | bool | `false` | Whether to create a Service |
| service.labels | string | `nil` | Labels for the Service |
| service.ports | string | `nil` | Ports for the Service |
| service.type | string | `"ClusterIP"` | Type of the Service |
| serviceAccount | object | `{"annotations":null,"create":false,"labels":null}` | Service Account configuration |
| serviceAccount.annotations | string | `nil` | Annotations for the Service Account |
| serviceAccount.create | bool | `false` | Whether to create a Service Account |
| serviceAccount.labels | string | `nil` | Labels for the Service Account |
| statefulSet | object | `{"affinity":{},"annotations":null,"containerPorts":null,"containerSecurityContext":null,"enabled":false,"envConfigMaps":null,"envMap":null,"envSecrets":null,"envVariables":null,"hostAliases":null,"imagePullSecrets":null,"initContainers":null,"labels":null,"lifecycle":null,"livenessProbe":null,"matchLabels":null,"nodeSelector":null,"readinessProbe":null,"resources":{},"securityContext":null,"serviceAccount":{"enabled":false},"sidecar":null,"startupProbe":{},"tolerations":null,"topologySpreadConstraints":null,"updateStrategy":"RollingUpdate","volumeClaimTemplates":null,"volumeMounts":null,"volumes":null,"workloadAnnotations":null,"workloadLabels":null}` | StatefulSet configuration |
| statefulSet.affinity | object | `{}` | Affinity rules for scheduling the pods |
| statefulSet.annotations | string | `nil` | Annotations for the StatefulSet's pod template (`spec.template.metadata.annotations`). Changing them rolls the pods. For the StatefulSet object itself use `workloadAnnotations`. |
| statefulSet.containerPorts | string | `nil` | Additional container ports |
| statefulSet.containerSecurityContext | string | `nil` | Security context for the container |
| statefulSet.enabled | bool | `false` | Whether to create a StatefulSet |
| statefulSet.envConfigMaps | string | `nil` | List of ConfigMap environment variables variable   - name of env variable inside container configMapName - name of kubernetes ConfigMap object configMapKey  - name of the key in ConfigMap object which holds the value |
| statefulSet.envMap | string | `nil` | Map of environment variables |
| statefulSet.envSecrets | string | `nil` | List of secret environment variables variable   - name of env variable inside container secretName - name of kubernetes secret object secretKey  - name of the key in secret object which holds the value |
| statefulSet.envVariables | string | `nil` | List of environment variables |
| statefulSet.hostAliases | string | `nil` | Host aliases for the pods |
| statefulSet.imagePullSecrets | string | `nil` | Registry pull secret for this StatefulSet (overrides `image.pullSecrets`). `null` (default) inherits `image.pullSecrets`; `""` opts this StatefulSet out of pull secrets. Example: imagePullSecrets: my-registry-cred |
| statefulSet.initContainers | string | `nil` | Init containers configuration |
| statefulSet.labels | string | `nil` | Labels for the StatefulSet's pod template (`spec.template.metadata.labels`). For the StatefulSet object itself use `workloadLabels`. |
| statefulSet.lifecycle | string | `nil` | Lifecycle hooks |
| statefulSet.livenessProbe | string | `nil` | Liveness probe configuration |
| statefulSet.matchLabels | string | `nil` | Match labels for the StatefulSet |
| statefulSet.nodeSelector | string | `nil` | Node selector for scheduling the pods |
| statefulSet.readinessProbe | string | `nil` | Readiness probe configuration |
| statefulSet.resources | object | `{}` | Resource requests and limits |
| statefulSet.securityContext | string | `nil` | Security context for the StatefulSet |
| statefulSet.serviceAccount | object | `{"enabled":false}` | Service account configuration |
| statefulSet.serviceAccount.enabled | bool | `false` | Whether to use the service account for statefulset |
| statefulSet.sidecar | string | `nil` | Sidecar containers configuration |
| statefulSet.startupProbe | object | `{}` | Startup probe configuration |
| statefulSet.tolerations | string | `nil` | Tolerations for scheduling the pods |
| statefulSet.topologySpreadConstraints | string | `nil` | Topology spread constraints for scheduling the pods |
| statefulSet.updateStrategy | string | `"RollingUpdate"` | Update strategy for the StatefulSet |
| statefulSet.volumeClaimTemplates | string | `nil` | Volume claim templates for the StatefulSet |
| statefulSet.volumeMounts | string | `nil` | Volume mounts for the container |
| statefulSet.volumes | string | `nil` | Volumes for the pod |
| statefulSet.workloadAnnotations | string | `nil` | Annotations for the StatefulSet object itself (`metadata.annotations`), never the pod template, so setting them does not roll the pods. Map, or a list of `{key, value}` items. Values must be strings, numbers or bools; a key that `commonAnnotations` or the chart already sets fails the render (it would be a duplicate YAML key). |
| statefulSet.workloadLabels | string | `nil` | Labels for the StatefulSet object itself (`metadata.labels`), never the pod template or the selector. Map, or a list of `{key, value}` items. Values must be strings, numbers or bools; a key that `commonLabels` or the chart already sets (e.g. `app.kubernetes.io/name`) fails the render (it would be a duplicate YAML key). |
