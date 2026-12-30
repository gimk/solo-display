solo: solo.swift
	swiftc -O -swift-version 5 -target arm64-apple-macosx13.0 solo.swift -o solo

install: solo
	mkdir -p $(HOME)/.local/bin
	cp solo $(HOME)/.local/bin/solo.tmp
	mv -f $(HOME)/.local/bin/solo.tmp $(HOME)/.local/bin/solo

clean:
	rm -f solo

check-version:
	@swift_version=$$(sed -n 's/^let version = "\(.*\)"$$/\1/p' solo.swift); \
	package_version=$$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\(.*\)".*$$/\1/p' package.json); \
	if [ -z "$$swift_version" ] || [ -z "$$package_version" ] || [ "$$swift_version" != "$$package_version" ]; then \
		echo "check-version: solo.swift version '$$swift_version' does not match package.json version '$$package_version'" >&2; \
		exit 1; \
	fi

.PHONY: install clean check-version
