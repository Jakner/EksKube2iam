# AWS CloudTrail → SQS → Vector Log Pipeline on EKS

A reference implementation of a centralized audit-log pipeline: **CloudTrail events land in S3, get queued in SQS, and are consumed and parsed by [Vector](https://vector.dev/) running inside an EKS cluster** — with pod-level AWS credentials handled by `kube2iam` instead of long-lived static keys.

```
CloudTrail ──▶ S3 ──▶ SQS ──▶ [ Vector pod on EKS ] ──▶ stdout / Vector API (:8686)
                                       ▲
                                 kube2iam DaemonSet
                              (IMDSv2 → IAM role per pod)
```

## Why kube2iam

Instead of baking AWS credentials into the Vector pod or attaching a broad IAM role to every node, `kube2iam` intercepts the pod's IMDS calls and hands back credentials scoped to the IAM role annotated on that specific pod. The Vector pod only ever gets the SQS permissions it actually needs (`ReceiveMessage`, `GetQueueAttributes`, `DeleteMessage`) — nothing else on the node can assume that role.

## What's in this repo

| Path | Purpose |
|---|---|
| `cluster-kube2iam.yaml` | `eksctl` cluster config — IMDSv2 enforced (`disableIMDSv1: true`), `t3.small` nodes across two AZs |
| `kube2iam-daemonset.yaml` | `kube2iam` DaemonSet deployed to `kube-system`, intercepts IMDS requests |
| `kube2iam-rbac.yaml` | RBAC for kube2iam to read pod annotations |
| `vector-deployment.yaml` | Vector deployment, pod annotated with the IAM role to assume via kube2iam |
| `vector-config-fixed.yaml` / `vector.yaml` | Vector config — SQS source, VRL `remap` transform to parse CloudTrail JSON, console sink |
| `vector-api-service.yaml` | LoadBalancer service exposing the Vector API (`:8686`) so `vector top` can be run against the live pipeline from a laptop |
| `test-pod.yaml`, `vector-test.yaml` | Scratch pods for verifying IMDS credentials and pipeline output |
| `polices/` | IAM policy documents |

## Quick start

Prerequisites: AWS CLI, `kubectl`, `eksctl`, and IAM permissions to create the cluster/roles below.

1. Create the EKS cluster: `eksctl create cluster -f cluster-kube2iam.yaml`
2. Create the `vector`, `kube-system`, and `kube2iam` namespaces
3. Deploy `kube2iam` (DaemonSet + RBAC) to `kube-system`
4. Deploy the Vector ConfigMap and Deployment, annotated with the IAM role ARN
5. Generate a CloudTrail event to test end-to-end (e.g. `aws s3 ls`, `aws ec2 describe-instances`), then watch it flow through with `kubectl logs` or `vector top` against the exposed API

Cleanup: `eksctl delete cluster -f cluster-kube2iam.yaml`

## Troubleshooting

If the pipeline doesn't show events flowing through, check credentials before checking Vector's config — this is the failure mode kube2iam setups run into most:

- **Verify the pod actually got IAM credentials from kube2iam**, not just that kube2iam is running: from inside the Vector pod, hit the IMDS endpoint (`curl http://169.254.169.254/latest/meta-data/iam/security-credentials/`) and confirm it returns the annotated role name, not a 404 or the node's own role.
- **Check the pod's IAM role annotation** matches the role kube2iam is configured to hand out — a typo here silently falls through to no credentials rather than an obvious error.
- **Confirm SQS permissions** on the role itself (`ReceiveMessage`, `GetQueueAttributes`, `DeleteMessage`) — a pod with valid credentials but the wrong policy fails at the SQS call, not at the IMDS step, so check both layers separately.
- Use `test-pod.yaml` / `vector-test.yaml` as minimal repro pods to isolate whether an issue is IAM/credentials vs. Vector config.

## Status

This is a working reference implementation, not a production-hardened deployment: single Vector replica (no HA), `stdout` sink for demo purposes (a real deployment would ship to OpenSearch/Elasticsearch/Loki/Kafka instead), and minimal RBAC. The architecture — IAM-scoped pod credentials via kube2iam, SQS as a durable buffer in front of the log processor — is the part meant to generalize to a production setup.

See [`gcp-vector-iam-integration`](https://github.com/Jakner/gcp-vector-iam-integration) for the equivalent pipeline built on GCP (Pub/Sub + GKE instead of SQS + EKS).
