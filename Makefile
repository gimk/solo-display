solo: solo.swift
	swiftc -O -swift-version 5 solo.swift -o solo

install: solo
	mkdir -p $(HOME)/.local/bin
	cp solo $(HOME)/.local/bin/solo.tmp
	mv -f $(HOME)/.local/bin/solo.tmp $(HOME)/.local/bin/solo

clean:
	rm -f solo

.PHONY: install clean
