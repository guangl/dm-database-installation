RUBY ?= ruby
SCRIPTS = install-dameng-dm8-standalone-linux.sh uninstall-dameng-dm8-standalone-linux.sh

.PHONY: build check test
build:
	$(RUBY) scripts/build.rb

check:
	$(RUBY) scripts/build.rb --check
	@set -e; for script in $(SCRIPTS); do bash -n "$$script"; zsh -n "$$script"; done

test: check
	@set -e; for test in tests/test_*.rb; do $(RUBY) "$$test"; done
