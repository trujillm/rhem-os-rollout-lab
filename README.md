# rhem-os-rollout-lab

I use this repo as a **simple create-and-test demo** for Red Hat Edge Manager (RHEM / flightctl): install Edge Manager on an OpenShift hub, enroll one bootc device, roll out an OS image through a Fleet, and collect evidence.

The setup stays small on purpose — hub + two bootc images (known-good and controlled-fail) + one EC2 device + a Make path from prerequisites through restore.

Deeper design and investigation notes are linked at the bottom.

## Already installed? Already logged in?

**You bring the OpenShift cluster.** This repo does **not** install or destroy the cluster. Point `KUBECONFIG` at a cluster that is already Available.

**Edge Manager, images, AMI, and the EC2 device** are what this lab creates (`make install-rhem` through `make provision` / enroll). Skip `install-rhem` if RHEM is already healthy on the hub.

**Logins you need before you start**

| Surface | Expectation |
|---|---|
| OpenShift (`oc`) | Logged in — `oc whoami` works with the `KUBECONFIG` in `config/env`. Re-run `oc login` if the session expired. |
| Edge Manager (`flightctl`) | After RHEM is up, `flightctl login` with a **user token** from `oc whoami -t` (not a ServiceAccount). Re-login when the token expires. |
| AWS | Credentials that can import AMIs and run EC2 in your region (static keys for bootc-image-builder — see [infra/ec2/README.md](infra/ec2/README.md)). |
| Registry | `podman login` (or `REGISTRY_AUTH_FILE`) for the OS image repo if it is private. |

`make prerequisites` checks most of this; fix auth failures before continuing.

## What you need beforehand

**On your laptop**

- `oc`, `flightctl`, `aws`, and `podman` on `PATH`
- SSH access to the device once it exists (key baked into the AMI — see [infra/ec2/README.md](infra/ec2/README.md))
- A local `config/env` (copy from `config/env.example`, fill every `REPLACE_ME`, never commit it)

**Hub**

- Existing OpenShift cluster with enough worker capacity for Edge Manager — default small IPI workers are often too tight; `flightctl-kv` needs roughly **m6i.xlarge** headroom on at least one worker ([hub/README.md](hub/README.md))
- After `make install-rhem` (or if already installed): healthy `flightctl` pods and reachable API + agent-api routes

**Registry and AWS**

- A registry repo you control (`OS_IMAGE_REPO`, typically Quay), plus pull credentials if private
- Subnet, security group, and key material in `config/env` (`EC2_*`)

**Network**

- The EC2 device must reach the flightctl **agent-api** over HTTPS and pull from your OS image registry. Laptop port-forwards are for operator troubleshooting only — the agent does not use them.

## Walkthrough

From the repo root, after `config/env` is filled and you are logged into `oc` (and AWS / registry as above):

```bash
make prerequisites   # CLI + env + hub/device readiness checks
make install-rhem    # install/refresh Edge Manager on the hub (skip if already healthy)
make build-images    # build/push known-good and controlled-fail bootc images
make ami             # turn the good image into an EC2 AMI
make provision       # launch the EC2 instance and record DEVICE_SSH / INSTANCE_ID
make enroll          # enroll + approve the device into Fleet os-rollout-test
make verify          # confirm Online / UpToDate baseline
make rollout-good    # Fleet points the device at a known-good OS image update
make rollout-failure # optional; may exit BLOCKED if greenboot custom checks cannot run
make collect-results # dump evidence under results/ (gitignored)
make restore         # Fleet back to known-good; TERMINATE_EC2=1 / DELETE_FLEET=1 are opt-in
```

After `install-rhem`, complete `flightctl login` before enroll/rollout if you have not already.

You can stop after `verify` if you only need “device is enrolled and healthy,” or continue through `rollout-good` for the main demo story.

Cluster destroy stays operator-owned (`openshift-install destroy`). Do not treat the lab EC2 as a cluster node — recovery notes are in [config/recovery-runbook.md](config/recovery-runbook.md).

## During the run

While targets are running, I usually watch:

- **Fleet / device status** — `flightctl get fleets`, `flightctl get devices` (and the device YAML) for Online / UpToDate / OutOfDate and the desired `os.image`
- **On the device** — SSH with `$DEVICE_SSH`, then `sudo bootc status` and agent/greenboot unit state if something stalls
- **Evidence** — `results/` timestamps from prereqs, verify, rollout, and collect; keep those local

If enroll or rollout gets stuck on a private registry, confirm pull credentials are on the device before digest-pinning `os.image`. Target order and gates are in [docs/design.md](docs/design.md).

## Secrets

This repository is public. Never commit kubeconfigs, pull secrets, tokens, or `config/env`.

## Deeper docs

| Doc | When to open it |
|---|---|
| [docs/design.md](docs/design.md) | Goal, what you bring vs what the lab creates, architecture |
| [docs/prerequisites.md](docs/prerequisites.md) | Full P1–P19 checklist |
| [docs/result.md](docs/result.md) | Latest investigation outcome |
| [docs/test1-notes.md](docs/test1-notes.md) / [docs/test2-notes.md](docs/test2-notes.md) | Rollout and failure-path notes |
| [docs/responsibility-matrix.md](docs/responsibility-matrix.md) | What Edge Manager vs OS owns |
| [docs/learning/00-learning-roadmap.md](docs/learning/00-learning-roadmap.md) | Learning path through the stack |
| [hub/README.md](hub/README.md) | Edge Manager install + worker capacity |
| [infra/ec2/README.md](infra/ec2/README.md) | AMI build and EC2 provisioning |
| [config/recovery-runbook.md](config/recovery-runbook.md) | Device recovery without touching the hub |
