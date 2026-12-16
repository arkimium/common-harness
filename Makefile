SBCL ?= sbcl

.PHONY: run configure compile build release install test unit integration clean

run:
	$(SBCL) --script run.lisp $(ARGS)

configure:
	./scripts/config.sh $(ARGS)

compile:
	./scripts/compile.sh

build:
	./scripts/build.sh $(ARGS)

release:
	./scripts/build.sh $(ARGS)

install: build
	./scripts/install.sh $(INSTALL_ARGS)

unit:
	$(SBCL) --script tests/unit.lisp

integration:
	python3 tests/integration.py

test: unit integration

clean:
	rm -rf dist build
