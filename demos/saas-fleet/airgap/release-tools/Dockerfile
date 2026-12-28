# The vendor's release tooling: the Kargo custom step saas-fleet-airgap-release
# (airgap-release.sh, in the byoc-airgap promotion on the sf-hub shard) and the
# laptop's drive export (vendor.sh, through lib.sh's rt). Built locally as
# sf-release-tools:demo and loaded into sf-internal-1; never pulled.
FROM debian:bookworm-slim
ARG TARGETARCH
ARG HELM_VERSION=v3.16.4
ARG YQ_VERSION=v4.44.6
ARG ORAS_VERSION=1.2.3
ARG COSIGN_VERSION=v3.1.7
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl jq tar \
 && rm -rf /var/lib/apt/lists/*
RUN curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-${TARGETARCH}.tar.gz" \
    | tar -xz -C /usr/local/bin --strip-components=1 "linux-${TARGETARCH}/helm" \
 && curl -fsSLo /usr/local/bin/yq "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_${TARGETARCH}" \
 && curl -fsSL "https://github.com/oras-project/oras/releases/download/v${ORAS_VERSION}/oras_${ORAS_VERSION}_linux_${TARGETARCH}.tar.gz" \
    | tar -xz -C /usr/local/bin oras \
 && curl -fsSLo /usr/local/bin/cosign "https://github.com/sigstore/cosign/releases/download/${COSIGN_VERSION}/cosign-linux-${TARGETARCH}" \
 && chmod +x /usr/local/bin/yq /usr/local/bin/cosign
COPY rt-lib.sh /usr/local/lib/rt-lib.sh
COPY airgap-release.sh vendor.sh /usr/local/bin/
