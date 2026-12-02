.PHONY: install install-menu uninstall test menu status

install:
	./install.sh

install-menu:
	./install.sh --menu

uninstall:
	./uninstall.sh

test:
	python3 tests/run.py

menu:
	cd menu && ./build.sh

status:
	heat status

.DEFAULT_GOAL := test
