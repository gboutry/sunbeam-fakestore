SHELL := /usr/bin/env bash
HARNESS := scripts/fakestore-harness.sh

.PHONY: setup build-fakestore configure-client build-canary seed-real-snaps publish-snap inject-a install-a inject-b refresh-b inject-c refresh-c evidence destroy all test

setup:
	$(HARNESS) setup

build-fakestore:
	$(HARNESS) build-fakestore

configure-client:
	$(HARNESS) configure-client

build-canary:
	$(HARNESS) build-canary

seed-real-snaps:
	$(HARNESS) seed-real-snaps

publish-snap:
	$(HARNESS) publish-snap

inject-a:
	$(HARNESS) inject-a

install-a:
	$(HARNESS) install-a

inject-b:
	$(HARNESS) inject-b

refresh-b:
	$(HARNESS) refresh-b

inject-c:
	$(HARNESS) inject-c

refresh-c:
	$(HARNESS) refresh-c

evidence:
	$(HARNESS) evidence

destroy:
	$(HARNESS) destroy

all:
	$(HARNESS) all

test:
	bash tests/test_harness_static.sh
