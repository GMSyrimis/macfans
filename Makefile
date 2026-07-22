PREFIX  ?= /usr/local
APP_BIN  = macfans-gui
VERSION  = $(shell /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)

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
	mkdir -p MacFans.app/Contents/MacOS MacFans.app/Contents/Resources
	cp Info.plist MacFans.app/Contents/
	cp $(APP_BIN) MacFans.app/Contents/MacOS/MacFans
	cp macfans    MacFans.app/Contents/MacOS/macfans-cli
	xcrun actool Assets.xcassets --compile MacFans.app/Contents/Resources \
		--platform macosx --minimum-deployment-target 13.0 \
		--app-icon AppIcon --output-partial-info-plist /dev/null
	codesign -f -s - MacFans.app

# Installer package
pkg: app
	pkgbuild --component MacFans.app --install-location /Applications \
		--scripts pkg/scripts --identifier com.macfans.app.pkg --version $(VERSION) \
		MacFans.pkg

install-cli: macfans
	install -d $(PREFIX)/bin
	install -m 755 macfans $(PREFIX)/bin/macfans

install: app install-sudoers
	cp -R MacFans.app /Applications/MacFans.app
	open /Applications/MacFans.app

install-sudoers:
	@echo "$(shell whoami) ALL=(root) NOPASSWD: /Applications/MacFans.app/Contents/MacOS/macfans-cli" | sudo tee /etc/sudoers.d/macfans > /dev/null
	sudo chmod 0440 /etc/sudoers.d/macfans

uninstall:
	pkill -x MacFans;
	rm -rf /Applications/MacFans.app
	rm -f $(PREFIX)/bin/macfans
	sudo rm -f /etc/sudoers.d/macfans

clean:
	rm -f macfans $(APP_BIN) MacFans.pkg
	rm -rf MacFans.app

.PHONY: all app pkg install install-cli uninstall clean
