# Licensed to Apache Software Foundation (ASF) under one or more contributor
# license agreements. See the NOTICE file distributed with
# this work for additional information regarding copyright
# ownership. Apache Software Foundation (ASF) licenses this file to you under
# the Apache License, Version 2.0 (the "License"); you may
# not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing,
# software distributed under the License is distributed on an
# "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
# KIND, either express or implied.  See the License for the
# specific language governing permissions and limitations
# under the License.
#

PROJECT := e2e
VERSION ?= latest
OUT_DIR = bin
HUB ?= docker.io/apache

GO := GO111MODULE=on go
GO_PATH = $(shell $(GO) env GOPATH)
GOARCH ?= $(shell $(GO) env GOARCH)
GOOS ?= $(shell $(GO) env GOOS)
HOST_GOOS = $(shell $(GO) env GOOS)
HOST_GOARCH = $(shell $(GO) env GOARCH)
# CGO is enabled only for native builds; cross-compilation requires target SDK
CGO_FLAG = $(shell if [ "$(os)" = "$(HOST_GOOS)" ] && [ "$(GOARCH)" = "$(HOST_GOARCH)" ]; then echo 1; else echo 0; fi)
GO_BUILD = $(GO) build
GO_TEST = $(GO) test
GO_LINT = $(GO_PATH)/bin/golangci-lint
GO_BUILD_LDFLAGS = -X github.com/apache/skywalking-$(PROJECT)/commands.version=$(VERSION)

PLATFORMS := windows linux darwin
os = $(word 1, $@)

RELEASE_BIN = skywalking-$(PROJECT)-$(VERSION)-bin
RELEASE_SRC = skywalking-$(PROJECT)-$(VERSION)-src

all: clean lint test build

.PHONY: lint
lint:
	$(GO_LINT) version || GOBIN=$(GO_PATH)/bin $(GO) install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.16.0
	$(GO_LINT) run -v ./...

.PHONY: fix-lint
fix-lint:
	$(GO_LINT) run -v --fix ./...

.PHONY: test
test: clean
	$(GO_TEST) ./... -coverprofile=coverage.txt -covermode=atomic
	@>&2 echo "Great, all tests passed."

windows: PROJECT_SUFFIX=.exe

.PHONY: $(PLATFORMS)
$(PLATFORMS):
	mkdir -p $(OUT_DIR)
	GOOS=$(os) GOARCH=$(GOARCH) CGO_ENABLED=$(CGO_FLAG) $(GO_BUILD) $(GO_BUILD_FLAGS) -ldflags "$(GO_BUILD_LDFLAGS)" -o $(OUT_DIR)/$(os)/$(PROJECT)$(PROJECT_SUFFIX) cmd/e2e/main.go

.PHONY: build
build: windows linux darwin

.PHONY: clean
clean:
	-rm -rf bin
	-rm -rf coverage.txt
	-rm -rf "$(RELEASE_BIN)"*
	-rm -rf "$(RELEASE_SRC)"*

.PHONY: verify
verify: clean lint test

.PHONY: docker
docker:
	docker build --no-cache . -t $(HUB)/$(PROJECT):$(VERSION)

release-src: clean
	-mkdir $(RELEASE_SRC)
	-cp ../NOTICE $(RELEASE_SRC)
	-rsync -av . $(RELEASE_SRC) --exclude $(RELEASE_SRC) --exclude .DS_Store
	-tar -zcvf $(RELEASE_SRC).tgz $(RELEASE_SRC)
	-rm -rf "$(RELEASE_SRC)"

release-bin: build
	-mkdir $(RELEASE_BIN)
	-cp -R bin $(RELEASE_BIN)
	-cp -R dist/* $(RELEASE_BIN)
	-cp -R CHANGES.md $(RELEASE_BIN)
	-cp -R README.adoc $(RELEASE_BIN)
	-cp -R ../NOTICE $(RELEASE_BIN)
	-tar -zcvf $(RELEASE_BIN).tgz $(RELEASE_BIN)
	-rm -rf "$(RELEASE_BIN)"

release: verify release-src release-bin
	gpg --batch --yes --armor --detach-sig $(RELEASE_SRC).tgz
	shasum -a 512 $(RELEASE_SRC).tgz > $(RELEASE_SRC).tgz.sha512
	gpg --batch --yes --armor --detach-sig $(RELEASE_BIN).tgz
	shasum -a 512 $(RELEASE_BIN).tgz > $(RELEASE_BIN).tgz.sha512

.PHONY: install
install: $(GOOS)
	-cp $(OUT_DIR)/$(GOOS)/$(PROJECT) $(DESTDIR)

.PHONY: uninstall
uninstall: $(GOOS)
	-rm $(DESTDIR)/$(PROJECT)

.PHONY: e2e-test
e2e-test: $(GOOS)
	- make build
	- ./bin/$(GOOS)/$(PROJECT) run -c ./test/e2e/e2e.yaml

.PHONY: e2e-test-compose-no-shell
# Run E2E test with Docker Compose to verify the setup with a container that has no shell
e2e-test-compose-no-shell:
	$(MAKE) $(GOOS)
	./bin/$(GOOS)/$(PROJECT) run -c ./test/e2e/compose-no-shell/e2e.yaml

.PHONY: e2e-test-kind
# Run E2E test with KinD to verify import-images functionality
e2e-test-kind:
	$(MAKE) $(GOOS)
	docker pull busybox:1.37.0
	printf 'FROM busybox:1.37.0\n' | docker build -t skywalking-infra-e2e/kind-local:test -
	./bin/$(GOOS)/$(PROJECT) run -c ./test/e2e/kind/e2e.yaml

.PHONY: e2e-test-kind-containerd-1.7
# Run E2E test with KinD on a containerd 1.7 node (kind v0.25's kindest/node:v1.28.15)
e2e-test-kind-containerd-1.7:
	$(MAKE) $(GOOS)
	./bin/$(GOOS)/$(PROJECT) run -c ./test/e2e/kind/containerd-1.7/e2e.yaml

.PHONY: e2e-test-kind-collect
# Run E2E test with KinD to verify collect-on-failure functionality
# This test intentionally fails verification to trigger file collection.
# It succeeds if the collected files exist at the expected output directory.
e2e-test-kind-collect:
	$(MAKE) $(GOOS)
	docker pull busybox:1.37.0
	rm -rf /tmp/e2e-collect-test
	./bin/$(GOOS)/$(PROJECT) run -c ./test/e2e/kind/collect-on-failure/e2e.yaml || true
	@echo "Verifying collected files..."
	@test -d /tmp/e2e-collect-test/default && echo "PASS: output directory created" || (echo "FAIL: output directory not found" && exit 1)
	@ls /tmp/e2e-collect-test/default/collect-test/describe.txt > /dev/null 2>&1 && echo "PASS: describe.txt collected" || (echo "FAIL: describe.txt not found" && exit 1)
	@ls /tmp/e2e-collect-test/default/collect-test/test-data/logs > /dev/null 2>&1 && echo "PASS: logs/ collected" || (echo "FAIL: logs/ not found" && exit 1)
	@ls /tmp/e2e-collect-test/default/collect-test/test-data/debug.txt > /dev/null 2>&1 && echo "PASS: debug.txt collected" || (echo "FAIL: debug.txt not found" && exit 1)
	@echo "All collect-on-failure checks passed."
