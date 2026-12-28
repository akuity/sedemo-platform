# saas-fleet demo. Variables go after the target:
#   make new-env NAME=sf-st-initech TIER=single-tenant TENANT=initech
.PHONY: config preflight login setup teardown state new-env del-env release release-bad release-errors rollback resume airgap airgap-setup signing usb bundle carry site-install site-import import check-syntax

# Your own org, instances and fork: writes config.env (see README: Run it yourself)
# make config AKUITY_ORG=... ARGOCD_INSTANCE=... KARGO_INSTANCE=... [REPO_URL=...] [GIT_BRANCH=...] [FORCE=1]
config:
	AKUITY_ORG="$(AKUITY_ORG)" ARGOCD_INSTANCE="$(ARGOCD_INSTANCE)" KARGO_INSTANCE="$(KARGO_INSTANCE)" REPO_URL="$(REPO_URL)" GIT_BRANCH="$(GIT_BRANCH)" AKUITY_SERVER="$(AKUITY_SERVER)" FORCE="$(FORCE)" ./configure.sh

preflight:
	./preflight.sh

# make login [ONLY="kargo argocd"] [AKUITY_SERVER=...] [ARGOCD_SERVER=...] [KARGO_API=...]
login:
	AKUITY_SERVER="$(AKUITY_SERVER)" ARGOCD_SERVER="$(ARGOCD_SERVER)" ARGOCD_CONTEXT="$(ARGOCD_CONTEXT)" KARGO_API="$(KARGO_API)" ./login.sh $(ONLY)

setup:
	./00-setup.sh

teardown:
	./99-teardown.sh

state:
	./state.sh

new-env:
	./new-env.sh "$(NAME)" "$(TIER)" "$(TENANT)"

del-env:
	./new-env.sh --delete "$(NAME)"

release:
	./release.sh "$(VERSION)"

release-bad:
	./release.sh "$(VERSION)" --bad

release-errors:
	./release.sh "$(VERSION)" --errors

rollback:
	./rollback.sh "$(STAGE)"

resume:
	./resume.sh $(STAGE)

airgap:
	./airgap-net.sh airgap

airgap-setup:
	./airgap-setup.sh

# Vendor side (connected): signing key and tools, the drive's install kit, one signed release
signing:
	./signing.sh

usb:
	./usb.sh

bundle:
	./bundle.sh "$(VERSION)"

# The walk into the data center: the drive onto the site's admin workstation
carry:
	./carry.sh

# Site side (inside the gap, on the workstation)
site-install:
	./site.sh install

# make site-import VERSION=x.y.z [NO_REFRESH=1]
site-import:
	./site.sh import "$(VERSION)" $(if $(NO_REFRESH),--no-refresh)

# The whole delivery of one approved release: export to the drive, carry it in, import at the site
import: bundle carry site-import

check-syntax:
	@for f in lib.sh test/checks.sh test/airgap-checks.sh test/run-through.sh $(wildcard *.sh) $(wildcard airgap/site/*.sh) $(wildcard airgap/release-tools/*.sh); do bash -n "$$f" || exit 1; done; echo "syntax OK"
