#!/usr/bin/env bash
# Stand up the local "production" cluster: kind + Kyverno + Argo CD (+ optional Falco).
#   ./scripts/bootstrap-kind.sh            # core
#   WITH_FALCO=1 ./scripts/bootstrap-kind.sh
set -euo pipefail
cd "$(dirname "$0")/.."
CLUSTER=${CLUSTER:-unmanaged-lab}
ARGOCD_VERSION=${ARGOCD_VERSION:-v3.6.3}

need() { command -v "$1" >/dev/null || { echo "missing: $1"; exit 1; }; }
need kind; need kubectl; need docker; need openssl; need helm

# 1. cluster
# Rootless podman's docker-compat API misreports cgroup support; use kind's native podman provider.
if docker info 2>/dev/null | grep -qi 'podman\|rootless'; then export KIND_EXPERIMENTAL_PROVIDER=podman; fi
if ! kind get clusters | grep -qx "$CLUSTER"; then
  kind create cluster --config kind-config.yaml --wait 120s
fi
kubectl config use-context "kind-$CLUSTER" >/dev/null

# 2. Kyverno (admission control / image signature verification)
helm repo add kyverno https://kyverno.github.io/kyverno/ >/dev/null 2>&1 || true
helm repo update kyverno >/dev/null
helm upgrade --install kyverno kyverno/kyverno -n kyverno --create-namespace \
  --set admissionController.replicas=1 --set backgroundController.replicas=1 \
  --set cleanupController.enabled=false --set reportsController.replicas=1 \
  --set features.policyExceptions.enabled=false \
  --wait --timeout 5m

# 3. Argo CD (GitOps — the cluster PULLS from git; CI never holds cluster creds)
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl apply -n argocd --server-side --force-conflicts \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/${ARGOCD_VERSION}/manifests/install.yaml" >/dev/null
kubectl -n argocd rollout status deploy/argocd-server --timeout=5m

# 4. Optional runtime threat detection
if [[ "${WITH_FALCO:-0}" == 1 ]]; then
  helm repo add falcosecurity https://falcosecurity.github.io/charts >/dev/null 2>&1 || true
  helm repo update falcosecurity >/dev/null
  helm upgrade --install falco falcosecurity/falco -n falco --create-namespace \
    --set driver.kind=modern_ebpf --set tty=true \
    --set falcosidekick.enabled=false --wait --timeout 5m
fi

# 5. Namespace + secrets (generated here, never committed. Enterprise: External Secrets + AWS Secrets Manager)
kubectl apply -f k8s/base/namespace.yaml >/dev/null
if ! kubectl -n payments get secret postgres >/dev/null 2>&1; then
  pg_pw=$(openssl rand -hex 24); jwt=$(openssl rand -hex 32)
  kubectl -n payments create secret generic postgres --from-literal=username=payments --from-literal=password="$pg_pw"
  kubectl -n payments create secret generic payments-api --from-literal=jwt-secret="$jwt" \
    --from-literal=database-url="postgresql+psycopg://payments:${pg_pw}@postgres:5432/payments"
fi

# 7. Policies, then the GitOps app
kubectl apply -f policies/kyverno/
if grep -q GITHUB_OWNER argocd/application.yaml; then
  echo "SKIP Argo CD app: run ./scripts/configure.sh <owner> <repo> first, then: kubectl apply -f argocd/application.yaml"
else
  kubectl apply -f argocd/application.yaml
fi

cat <<MSG

✅ Cluster ready.
  Argo CD UI:   kubectl -n argocd port-forward svc/argocd-server 8443:443   → https://localhost:8443
  admin pass:   kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
  App:          kubectl -n payments port-forward svc/payments-api 8080:80   → http://localhost:8080/healthz
MSG
