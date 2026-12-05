# syntax=docker/dockerfile:1.7
# Hardened multi-stage build:
#  - deps installed with --require-hashes (tamper-evident supply chain)
#  - runtime image has no pip/setuptools, no compiler, no shell tools we don't need
#  - runs as an unprivileged numeric UID (works with runAsNonRoot + readOnlyRootFilesystem)
#  - base image pinned to its multi-arch index digest; Dependabot bumps tag + digest together

FROM python:3.15-slim-bookworm@sha256:498829c717b1e59fc42f0e7865eafe4e04ca0f70a3769d4ae70ba218df54507c AS build
ENV PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1 PYTHONDONTWRITEBYTECODE=1
RUN python -m venv /opt/venv
ENV PATH=/opt/venv/bin:$PATH
COPY requirements.txt /tmp/requirements.txt
RUN pip install --require-hashes --no-deps -r /tmp/requirements.txt \
 && (pip uninstall -y pip setuptools wheel 2>/dev/null || true)
COPY src/ /opt/app/

FROM python:3.15-slim-bookworm@sha256:498829c717b1e59fc42f0e7865eafe4e04ca0f70a3769d4ae70ba218df54507c AS runtime
LABEL org.opencontainers.image.title="secure-payments-api" \
      org.opencontainers.image.description="DevSecOps reference payments API" \
      org.opencontainers.image.licenses="MIT"
RUN apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/* \
 && (pip uninstall -y pip setuptools wheel 2>/dev/null || true) \
 && groupadd --system --gid 10001 app \
 && useradd --system --uid 10001 --gid app --no-create-home --shell /usr/sbin/nologin app
COPY --from=build /opt/venv /opt/venv
COPY --from=build --chown=root:root --chmod=0555 /opt/app /opt/app
ENV PATH=/opt/venv/bin:$PATH \
    PYTHONPATH=/opt/app \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    APP_ENV=prod \
    WEB_CONCURRENCY=2
USER 10001:10001
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=3s --retries=3 \
  CMD ["python", "-c", "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8080/healthz',timeout=2).status==200 else 1)"]
# Worker count comes from WEB_CONCURRENCY (uvicorn reads it). On K8s use 1 and scale replicas.
ENTRYPOINT ["uvicorn", "payments.main:app", "--host", "0.0.0.0", "--port", "8080", \
            "--proxy-headers", "--no-server-header"]
