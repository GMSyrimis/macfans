PREFIX ?= /usr/local
APP_BIN = macfans-gui

all: macfans app

# CLI tool
macfans: macfans.swift
	swiftc -O -o $@ $<

# Menu bar app binary
$(APP_BIN): MacFansApp.swift
	swiftc -O -o $@ $< -framework AppKit -framework IOKit

# Bundle the .app
app: macfans $(APP_BIN)
	rm -rf MacFans.app
	mkdir -p MacFans.app/Contents/MacOS
	cp Info.plist MacFans.app/Contents/
	cp $(APP_BIN) MacFans.app/Contents/MacOS/MacFans
	cp macfans    MacFans.app/Contents/MacOS/macfans-cli
	codesign -f -s - MacFans.app

install-cli: macfans
	install -d $(PREFIX)/bin
	install -m 755 macfans $(PREFIX)/bin/macfans

install: app
	cp -R MacFans.app /Applications/MacFans.app

uninstall:
	rm -rf /Applications/MacFans.app
	rm -f $(PREFIX)/bin/macfans

clean:
	rm -f macfans $(APP_BIN)
	rm -rf MacFans.app

.PHONY: all app install install-cli uninstall clean
