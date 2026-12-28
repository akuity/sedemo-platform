# The site admin workstation inside the air gap: the machine someone plugs
# the vendor's USB drive into. It already has the customer's usual tools
# (kubectl, oras, cosign, jq) and a kubeconfig for the site cluster; it is
# built while the laptop is online, before the air gap, like any workstation
# provisioned before the vendor shows up. iptables is for the demo's air-gap
# rules (airgap-net.sh), not something the site needs.
FROM debian:bookworm-slim
ARG TARGETARCH
ARG KUBECTL_VERSION=v1.37.0
ARG ORAS_VERSION=1.2.3
ARG COSIGN_VERSION=v3.1.7
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl jq iptables tar coreutils \
 && rm -rf /var/lib/apt/lists/*
RUN curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${TARGETARCH}/kubectl" \
 && curl -fsSL "https://github.com/oras-project/oras/releases/download/v${ORAS_VERSION}/oras_${ORAS_VERSION}_linux_${TARGETARCH}.tar.gz" \
    | tar -xz -C /usr/local/bin oras \
 && curl -fsSLo /usr/local/bin/cosign "https://github.com/sigstore/cosign/releases/download/${COSIGN_VERSION}/cosign-linux-${TARGETARCH}" \
 && chmod +x /usr/local/bin/kubectl /usr/local/bin/cosign
WORKDIR /root
CMD ["sleep", "infinity"]
