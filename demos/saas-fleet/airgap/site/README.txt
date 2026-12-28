Vendor release drive for an air-gapped site
===========================================

Mount the drive on the site admin workstation at /media/usb, then:

  First time only:  bash /media/usb/install.sh
      Pins vendor.pub as the trusted vendor key (confirm the printed
      fingerprint with the vendor through another channel), verifies the
      drive, installs the site scripts in /opt/vendor-site, imports the
      agent images, installs the agent and the site's root Application.

  Each release:     bash /opt/vendor-site/import.sh <version>
      Verifies the drive with the pinned key and the pinned scripts, imports
      releases/bundle-<version>.tar (chart and images), and asks the site's
      Argo CD to deploy it. --no-refresh leaves that to its next poll.

Nothing is imported unless SHA256SUMS is signed by the pinned vendor key,
every file matches it, and every image and chart carries a valid vendor
signature. Content lands in the registry's incoming/ path first; only when
every signature checks out is it copied to the paths the cluster pulls from.

The workstation needs kubectl (with access to the site cluster), oras,
cosign and sha256sum, and network access to the site registry only.

Contents:
  SHA256SUMS, SHA256SUMS.sigstore.json   checksums of every file, signed
  vendor.pub                             the vendor's public signing key
  install.sh, import.sh, lib.sh          the site scripts
  install/                               agent manifests, site config, agent images
  releases/                              one bundle per release
