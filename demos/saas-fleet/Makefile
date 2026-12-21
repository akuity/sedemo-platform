# saas-fleet demo. Variables go after the target:
#   make new-env NAME=sf-st-initech TIER=single-tenant TENANT=initech
.PHONY: setup teardown state new-env del-env release release-bad release-errors rollback resume airgap airgap-setup bundle import check-syntax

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

bundle:
	./bundle.sh "$(VERSION)"

import:
	./import.sh "out/bundle-$(VERSION).tar"

check-syntax:
	@for f in lib.sh test/checks.sh test/airgap-checks.sh test/run-through.sh $(wildcard *.sh); do bash -n "$$f" || exit 1; done; echo "syntax OK"
