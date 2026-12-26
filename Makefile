# Marque
#
#   make          build build/Marque.app
#   make run      build and open it
#   make install  copy the app to /Applications
#   make test     run the tests of the editor and of the core
#   make smoke    run a copy of the app against Examples/site and check it,
#                 in the background. It asks before it takes the keyboard
#                 to check typing. `make smoke QUIET=1` does not ask, and
#                 leaves the typing out
#   make icon     draw the app icon again
#   make clean

APP := build/Marque.app
# The smoke test runs a copy of its own, so it never replaces an app that
# is open.
TEST_APP := build/test/Marque.app
CONFIG ?= release

# Xcode's toolchain when there is one: `swift test` needs the Testing
# framework that comes with it. Building alone works with the command line
# tools as well. Set DEVELOPER_DIR yourself to choose another.
ifeq ($(origin DEVELOPER_DIR),undefined)
ifneq ($(wildcard /Applications/Xcode.app/Contents/Developer),)
export DEVELOPER_DIR := /Applications/Xcode.app/Contents/Developer
endif
endif

# How the executable is built. See scripts/swift-build.sh.
SWIFT_BUILD := scripts/swift-build.sh

.PHONY: app editor run test smoke install icon clean
.DEFAULT_GOAL := app

# Local.mk, when there is one, has what is your own about building on this
# Mac and is not for the repository: a BUNDLE_ID, and FINISH, a command to
# run on an app once it is built.
-include Local.mk

app: editor
	$(SWIFT_BUILD) -c $(CONFIG)
	$(if $(BUNDLE_ID),BUNDLE_ID="$(BUNDLE_ID)" )scripts/bundle.sh $(CONFIG) $(APP)
	$(call FINISH,$(APP))

editor: Editor/dist/editor.js

Editor/node_modules/.package-lock.json: Editor/package.json Editor/package-lock.json
	cd Editor && npm install
	@touch $@

Editor/dist/editor.js: Editor/node_modules/.package-lock.json Editor/build.mjs Editor/licenses.mjs $(wildcard Editor/src/*)
	cd Editor && npm run build

run: app
	open $(APP)

test: Editor/node_modules/.package-lock.json
	cd Editor && npm test
	swift test

# The copy that is tested has the test compiled into it, which the app
# itself has not, and so it is built apart, under an identifier of its own:
# what it remembers and the stylesheets it makes are then not those of the
# app. It keeps its library of stylesheets on this Mac.
SMOKE_BUILD := --scratch-path .build/smoke -Xswiftc -DMARQUE_SMOKE
SMOKE_ID = $(or $(BUNDLE_ID),$(shell /usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" Support/Info.plist)).smoke

smoke: editor
	$(SWIFT_BUILD) -c $(CONFIG) $(SMOKE_BUILD)
	SWIFT_BUILD_FLAGS="$(SMOKE_BUILD)" BUNDLE_ID="$(SMOKE_ID)" scripts/bundle.sh $(CONFIG) $(TEST_APP)
	$(call FINISH,$(TEST_APP))
	$(if $(QUIET),MARQUE_SMOKE_QUIET=1 )scripts/smoke.sh $(TEST_APP)

install: app
	@if pgrep -f "^/Applications/Marque.app/Contents/MacOS/Marque" >/dev/null; then \
		echo "/Applications/Marque.app is open. Quit it first." >&2; exit 1; fi
	rm -rf /Applications/Marque.app
	cp -R $(APP) /Applications/Marque.app
	@echo "Installed /Applications/Marque.app"

icon:
	swift scripts/make-icon.swift

clean:
	rm -rf .build build Editor/dist
