# Secure Payments — DevSecOps reference pipeline

An enterprise-style, security-critical service (a payments ledger API) wrapped in a
full DevSecOps pipeline. **Runs at $0**: GitHub Actions + GitHub Container Registry (public repo) + a local kind cluster
acting as "production". (An optional AWS ECR variant is in `infra/aws-ecr-optional/`.)

```
dev laptop ──pre-commit (gitleaks, hadolint)──► GitHub PR
                                                   │
        ┌───────────── GitHub Actions (ci.yml) ────┴──────────────────────────────┐
        │ gitleaks │ semgrep │ CodeQL │ pip-audit+trivy fs │ pytest │ checkov+kubeconform+hadolint
        │                         ▼ all green                                      │
        │      docker build ─► trivy image gate ─► Syft SBOM ─► ZAP DAST (compose) │
        │                         ▼ main only, env "production"                    │
        │  GITHUB_TOKEN ─► push GHCR (tag=sha, deploy by digest) ─► cosign sign+attest │
        │                         ▼                                                │
        │     commit new digest to k8s/overlays/prod (GitOps)                      │
        └──────────────────────────┬───────────────────────────────────────────────┘
                                   ▼  (pull, never push)
   kind cluster:  Argo CD ─► Kyverno admission (signature, SBOM, registry, hardening)
                         ─► Pod Security "restricted" ─► NetworkPolicies (default deny)
                         ─► Falco runtime detection (optional)
```

## Security controls map

| Stage | Control | Tool | Gate |
|---|---|---|---|
| Code | Secrets in git history | gitleaks | fail on any finding |
| Code | SAST | Semgrep (OWASP Top 10, Python, Dockerfile, GH Actions), CodeQL | fail on finding |
| Deps | Known-vulnerable deps | pip-audit, Trivy fs | fail on any / fixable HIGH+ |
| Deps | Tampered packages | `pip --require-hashes` lockfiles | install fails |
| Test | AuthN/AuthZ abuse cases (IDOR, alg=none, enumeration, overdraft) | pytest | fail + 85% coverage |
| IaC | K8s/Dockerfile/Workflow (+ optional Terraform) misconfig | Checkov, hadolint, kubeconform | fail |
| Image | OS/lib CVEs, embedded secrets | Trivy image | fail on fixable HIGH+ |
| Image | SBOM | Syft (CycloneDX) | attested |
| Runtime test | DAST | OWASP ZAP API scan from OpenAPI | fail on rules in `security/zap-rules.tsv` |
| Release | No static registry creds | ephemeral `GITHUB_TOKEN` with `packages: write`, only in the `production` env job | — |
| Release | Provenance | Cosign keyless signature + SBOM + vuln attestations (Rekor) | verified in CI |
| Release | Immutable artifacts | deploy by digest (`@sha256:`), never by tag | — |
| Deploy | GitOps, drift auto-revert | Argo CD (restricted AppProject) | — |
| Admit | Only signed images from our workflow | Kyverno `verifyImages` | pod rejected |
| Admit | Registry allowlist, no `:latest`, RO rootfs, limits, no SA token | Kyverno | pod rejected |
| Admit | Non-root, no privesc, seccomp, drop ALL caps | Pod Security Admission `restricted` | pod rejected |
| Network | Zero-trust east/west | NetworkPolicy default-deny | — |
| Runtime | Threat detection (shell in container, etc.) | Falco | alert |
| Pipeline | Supply chain of the pipeline itself | Actions pinned to SHAs, least-privilege `permissions`, harden-runner | — |

## Setup (one time)

### 0. Prereqs
`docker`/podman, `kind`, `kubectl`, `helm`, `gh`. A **public** GitHub repo. (Rootless podman: see
https://kind.sigs.k8s.io/docs/user/rootless/. Needs `Delegate=yes` + iptables modules, then reboot.)

### 1. Fill in placeholders
```bash
./scripts/configure.sh <github-owner> <github-repo>
```

### 2. GitHub repo settings
* **Settings → Environments → New environment `production`**. Restrict it to branch `main`, and optionally add yourself as a required reviewer for a 4-eyes release approval.
* **Settings → Actions → General → Workflow permissions**: read-only (each job requests what it needs).
* **Branch protection on `main`**: require PR + the CI checks. (If PRs are required for everyone, let `github-actions[bot]` bypass, or change the `gitops` job to open a PR instead of pushing.)
* **Settings → Code security**: enable Dependabot alerts, secret scanning + push protection.

### 3. Local "production" cluster
```bash
./scripts/bootstrap-kind.sh                 # kind + Kyverno + Argo CD + secrets + policies
WITH_FALCO=1 ./scripts/bootstrap-kind.sh    # also Falco (needs ~1GB extra RAM)
```

### 4. Ship
```bash
git add -A && git commit -m "initial" && git push -u origin main
```
After the first green run: **GitHub → your profile → Packages → secure-payments-api →
Package settings → Change visibility → Public**. (New GHCR packages start private, and the cluster
pulls anonymously.) Then the `gitops` job's digest commit → Argo CD syncs → Kyverno verifies the
signature → pods start.

## Cloud cluster: k3s on AWS EC2 (`infra/aws-k3s/`)

A second, cloud-hosted cluster that Argo CD keeps in sync with **the same repo and the same signed digest** as kind.

| Control | How |
|---|---|
| Zero inbound ports | security group has **no ingress rules**: no SSH, no public API, no public app |
| Identity-based access | kubectl + app via **SSM port forwarding** (`scripts/aws-tunnel.sh`): IAM-authenticated, logged, works from any IP (incl. mobile CGNAT) |
| Instance hardening | IMDSv2 required, hop limit 1 (pods can't reach instance creds), encrypted gp3, SSM-only role |
| k8s hardening | k3s `--secrets-encryption`, `--protect-kernel-defaults`, kube-router NetworkPolicies |
| Platform as GitOps | `clusters/aws/apps`: Kyverno chart → policies → payments, ordered by sync waves |
| Cost guardrail | AWS Budget ($15/mo default) with email alerts at 50% actual / 100% forecast |

```bash
# one-time: attach infra/aws-k3s/deployer-iam-policy.json (fill AWS_ACCOUNT_ID) to your IAM user
# region: ap-southeast-2 (Sydney); us-east-1 is denied by this account's AWS-managed SCP
cd infra/aws-k3s && cp example.tfvars terraform.tfvars   # set alert_email
terraform init && terraform apply                        # ~5 min bootstrap after apply
# needs the Session Manager plugin: https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html
../../scripts/aws-kubeconfig.sh
../../scripts/aws-tunnel.sh &            # 127.0.0.1:16443 (API), 127.0.0.1:8443 (app)
export KUBECONFIG=~/.kube/k3s-aws.yaml && kubectl get applications -n argocd
curl -k https://127.0.0.1:8443/healthz
terraform destroy                                        # stop all charges
```

## Try to break it (prove the controls work)
```bash
# 1. Unsigned image is rejected at admission
kubectl -n payments run evil --image=ghcr.io/naveenducara-design/secure-payments-api:anything
# 2. Docker Hub image rejected
kubectl -n payments run evil --image=nginx
# 3. Privileged pod rejected by Pod Security
kubectl -n payments run evil --image=nginx --privileged
# 4. Drift: Argo CD reverts manual edits
kubectl -n payments scale deploy/payments-api --replicas=0 && sleep 20 && kubectl -n payments get deploy
# 5. Commit a fake AWS key on a branch, open a PR → gitleaks fails the build
# 6. Add `requests==2.5.0` to requirements → pip-audit fails the build
# 7. Falco: kubectl -n payments exec deploy/payments-api -- python -c "import os;os.system('id')" ; kubectl -n falco logs ds/falco
```

## Known lab trade-offs vs. real enterprise
* **kind ≠ EKS**: no IRSA/Pod Identity, cloud load balancers or managed control plane.
* **Public image** on GHCR. Enterprise registries are private, with pull credentials from workload identity.
* **Secrets** are generated by the bootstrap script into K8s Secrets. Enterprise: External Secrets Operator + AWS Secrets Manager, etcd encryption with KMS.
* **Postgres in-cluster** instead of RDS (RDS free tier exists but adds egress/networking from kind).
* **Optional AWS variant**: Terraform state is local, and the deployer IAM policy can create `gha-*` roles with any inline policy (a privilege-escalation path). Enterprise: S3 state backend and a permissions boundary.
* **TLS / ingress / WAF** omitted locally; in AWS put ALB + WAF + ACM in front.
