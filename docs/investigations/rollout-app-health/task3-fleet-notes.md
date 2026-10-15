# Task 3 — app-health-rollout Fleet

## Manifest

- Path: `fleet/fleet-app-health-rollout.yaml`
- Name: `app-health-rollout`
- Selector / template label: `fleet=app-health-rollout` (no enrolled device carries this label today; OS device remains `fleet=os-rollout-test` per S1).

## Confirmed spec fields (live evidence, Task 2)

| Field | Value / note |
| --- | --- |
| `spec.selector.matchLabels` | `fleet: app-health-rollout` |
| `spec.template.metadata.labels` | same |
| `spec.template.spec.os.image` | digest pin aligned with `Fleet/os-rollout-test` |
| `spec.template.spec.applications` | `[]` (stub until Task 4) |
| `spec.template.spec.config` | `[]` |
| `spec.template.spec.systemd.matchPatterns` | `healthcheck-demo.service` |

## BLOCKED — not authored in YAML

| Topic | Status |
| --- | --- |
| `spec.rolloutPolicy` | **Absent** on live Fleet; no CRD OpenAPI on hub |
| Canary / batch sizing | **Absent** — harness intent: canary limit 1, then remaining devices |
| `successThreshold` | **Absent** — harness intent: `100%` when field is confirmed |
| Disruption budget | **Absent** — omit until proven |

Validation: `flightctl apply --dry-run -f fleet/fleet-app-health-rollout.yaml` (see Task 3 report).
