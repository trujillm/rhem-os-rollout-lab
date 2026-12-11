# Edge Manager OS Rollout Demo — Design

**Date:** 2026-10-01 (goal refreshed 2026-12-11)  
**Repo:** [trujillm/rhem-os-rollout-lab](https://github.com/trujillm/rhem-os-rollout-lab) (public)  
**Status:** Implemented/Executed — Test 1 PASS, Test 2 BLOCKED (feasibility gate), restore script ready (not yet run). See `docs/result.md`.

## 1. Goal

Build and run a **simple Edge Manager (RHEM / flightctl) demo** that you can use to create, enroll, and test OS image rollout on a single bootc device.

Concretely, exercise whether Edge Manager can:

1. Roll out an OS image through Fleet configuration (`spec.os.image`).
2. Report device and Fleet state during that rollout.
3. Correctly reflect recovery when a new image fails OS health validation (bootc + greenboot), **if** those prerequisites are present.

Separate responsibility:

| Layer | Owns |
|---|---|
| **Edge Manager (RHEM)** | Desired OS image via Fleet, orchestration, device/Fleet status reporting |
| **OS** | bootc stage/switch/reboot, greenboot health, automatic rollback |
| **App/config** | Deliberate failure mechanism used only for Test 2 |

This is a lean create-and-test harness for demos and validation. PASS / FAIL / BLOCKED are all valid outcomes. Do **not** implement missing product rollback features.

## 2. What must already exist vs what this repo creates

| Already required (bring your own) | Created / installed by this lab |
|---|---|
| OpenShift cluster (Available) and a working `KUBECONFIG` | RHEM / flightctl on the hub (`make install-rhem`) |
| Logged in: `oc` against that cluster | Bootc OS images (good / bad) pushed to your registry |
| AWS credentials + networking (subnet, SG, region) | AMI from the good image, then the EC2 device |
| Registry you control (e.g. Quay) and pull auth if private | Fleet apply, enroll/approve, rollout, evidence, restore |
| Operator CLIs on PATH: `oc`, `flightctl`, `aws`, `podman` | |

**Not in scope for this repo:** installing or destroying the OpenShift cluster itself (`openshift-install` / your IPI profile stays operator-owned).

### Login expectations

Before `make prerequisites` / the walkthrough:

1. **OpenShift** — `KUBECONFIG` set (via `config/env`) and you can run `oc whoami` successfully. If the session expired, `oc login` first.
2. **Edge Manager CLI** — after RHEM is up, `flightctl login` with a **real user token** (`oc whoami -t`), not a ServiceAccount token. Re-login if the token expires.
3. **AWS** — profile or env credentials that can create/import AMIs and run EC2 in the target region (static keys for bootc-image-builder; see `infra/ec2/README.md`).
4. **Registry** — `podman login` (or `REGISTRY_AUTH_FILE`) for pushing/pulling OS images.

## 3. Architecture

```text
[Laptop]  oc / flightctl / aws / ssh
    |
    v
[OpenShift hub]                    (existing cluster; same region as device)
    namespace flightctl → RHEM
    routes: flightctl API + agent-api
    |
    |  Fleet/os-rollout-test   (flightctl apply)
    |  selector: fleet=os-rollout-test
    |  template.spec.os.image = <oci bootc digest>
    v
[1× EC2 bootc]  os-rollout-test-01
    flightctl-agent + bootc + greenboot(+flightctl-greenboot)
    known-good image A  <-->  controlled-fail image B
```

### Components

| Piece | Choice |
|---|---|
| Management plane | Existing OpenShift cluster (operator-provided) |
| Edge Manager | Install into `flightctl` via `make install-rhem` (chart / supported OpenShift path) |
| Device | Separate small EC2 (e.g. `m6i.large`), same region as the hub |
| OS images | Two bootc OCI images (x86_64), pushed to a registry the operator controls |
| Fleet apply | `flightctl apply` from this repo |
| Evidence | `results/` dumps (gitignored) |

### Explicitly out of scope

- OpenShift Virtualization / KubeVirt for the device
- Extra demo platforms (GPU / ROS / multi-robot fleets, etc.)
- Implementing greenboot into unrelated golden images
- New rollback mechanisms beyond stock bootc/greenboot
- Secrets in git
- Cluster create/destroy automation

## 4. Repository

- **Name:** `rhem-os-rollout-lab`
- **Owner:** `trujillm`
- **Visibility:** public
- **Purpose:** Simple Edge Manager create/test/demo harness for OS rollout

### Layout

```text
README.md
Makefile
config/env.example
config/recovery-runbook.md
docs/design.md
fleet/fleet-os-rollout-test.yaml
image/Containerfile.good
image/Containerfile.bad
image/greenboot/
scripts/00-prereqs.sh
scripts/10-build-images.sh
scripts/20-provision-ec2.sh
scripts/30-enroll-approve.sh
scripts/40-rollout-good.sh
scripts/50-rollout-failure.sh
scripts/60-collect-evidence.sh
scripts/70-restore.sh
infra/ec2/
results/.gitkeep
.gitignore
```

## 5. Hub (Edge Manager on OpenShift)

1. Confirm the cluster is Available (`oc get clusterversion`) — cluster must already exist.
2. Install RHEM / flightctl into namespace `flightctl` via `make install-rhem` (or skip if already healthy).
3. Keep the management plane lean: no unrelated GitOps sync for this demo.
4. Operator login must use a **real user token** (`oc login` → `oc whoami -t` → `flightctl login`).
5. EC2 must reach the **agent-api** route over a stable HTTPS endpoint. Laptop `oc port-forward` is for operator CLI troubleshooting only — not for the agent.

Worker capacity: small default IPI workers are often too tight; `flightctl-kv` needs roughly **m6i.xlarge** headroom on at least one worker. See `hub/README.md`.

## 6. Device and images (EC2)

### EC2

- Same region as the hub.
- Size: small (target `m6i.large` unless disk/CPU proves insufficient for bootc).
- Access: SSH from laptop and/or SSM Session Manager.
- Egress: HTTPS to agent-api and container registry.
- Identity: enroll as device `os-rollout-test-01` with labels matching Fleet selector.

### Images

- **A (known-good):** RHEL image-mode (bootc) base + flightctl-agent + greenboot / flightctl-greenboot + healthy marker.
- **B (controlled-fail):** Same lineage as A, plus a greenboot **required** check that fails deterministically (e.g. presence of `/etc/rhem-os-rollout-test/FAIL`).
- Digest-pin image refs in Fleet and in evidence.
- First boot of the EC2 must be image-mode on **A** (AMI/disk derived from A). Avoid “stock RHEL then maybe bootc later” as the primary path — that muddies package-mode vs image-mode evidence.

### Test 2 feasibility gate

Before inducing failure, verify on the live agent build whether:

- Custom `required.d` checks still trigger rollback, **or**
- Only flightctl-shipped greenboot checks matter.

If neither can safely induce failure → mark Test 2 **BLOCKED**; do not invent a custom rollback mechanism.

## 7. Tests

### Test 1 — Successful OS rollout

Preconditions: hub reachable, logged into `oc`/`flightctl`, device enrolled, image A pullable, device can reboot safely.

Action: set Fleet `spec.os.image` to digest A (or A→A' if already on A for a visible transition), apply, wait through stage/reboot.

**PASS:** Device runs A; Edge Manager Online + UpToDate (or documented live enums); bootc agrees.  
**FAIL:** Spec accepted but bootc/Edge Manager disagree, or never reaches A.  
**BLOCKED:** API/agent/registry/reboot path missing.

### Test 2 — Health failure and recovery

Gate: greenboot wired, previous deployment retained, console/SSH recovery documented.

Action: point Fleet at B; observe health failure and automatic rollback to A (or execute recovery runbook).

**PASS:** Auto-rollback to A; Edge Manager reports non-success for B distinctly.  
**FAIL:** Mis-reporting or no rollback when health failed.  
**BLOCKED:** Missing greenboot path or unsafe to induce failure.

### Evidence

Central collector dumps flightctl JSON, bootc status, package versions, agent/greenboot journals, UTC timestamps. Fill a responsibility matrix from evidence only.

### Restore / teardown

1. Return device to known-good A (or decommission).
2. Delete test Fleet after device is safe.
3. Terminate EC2.
4. Optionally uninstall RHEM; cluster destroy remains outside this repo.

## 8. Prerequisites

Hard gates include: Edge Manager ~1.3, operator logged into OpenShift and flightctl, hub reachable, bootc EC2 creatable and enrolled, registry pull, reboot path, Test-2-only greenboot/recovery gates, test Fleet isolated from other hub workloads.

Live checklist: `docs/prerequisites.md`. Operator walkthrough: `README.md`.

## 9. Risks

| Risk | Mitigation |
|---|---|
| Secrets in public repo | `config/env` gitignored; examples only; never commit kubeconfig/pull-secret |
| Agent cannot reach API | Prove agent-api reachability from EC2 before enroll |
| Custom greenboot checks disabled by product | Feasibility probe before Test 2 |
| Bricked EC2 | Recovery runbook + terminate/rebuild from A |
| Confusing OpenShift nodes with the device under test | Never enroll masters/workers as the OS-rollout subject |
| Expired oc / flightctl session | Re-login before enroll/rollout; prereqs script surfaces auth failures |

## 10. Done when

1. Prerequisites table filled against this AWS lab.
2. Test 1 executed or BLOCKED with evidence.
3. Test 2 executed only if safe; otherwise BLOCKED with gap.
4. Edge Manager vs OS vs app/config recorded separately.
5. Environment restored / EC2 terminated as appropriate.
6. Result: PASS / FAIL / BLOCKED with expected vs observed.

## 11. Decisions log

| Decision | Choice |
|---|---|
| Shape | Lean OpenShift hub + one EC2 bootc device |
| Hub | Operator-provided OpenShift cluster |
| Device | Separate EC2 bootc (not KubeVirt) |
| New repo | `trujillm/rhem-os-rollout-lab` public |
| Fleet delivery | `flightctl apply` from this repo |
| Image failure mechanism | Greenboot required check on image B (if product honors it) |
