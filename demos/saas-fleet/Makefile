# saas-fleet demo. Variables go after the target:
#   make new-env NAME=sf-st-initech TIER=single-tenant TENANT=initech
.PHONY: setup teardown state new-env del-env release release-bad release-errors rollback resume mirror check-syntax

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

mirror:
	./mirror.sh "$(VERSION)"

check-syntax:
	bash -n lib.sh test/checks.sh $(wildcard *.sh)
