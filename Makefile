.PHONY: test xctest build app dmg run clean plugin-deps plugin plugin-test

APP_BUNDLE := build/Antigravity Usage Monitor.app

test:
	swift run UsageCoreSelfTest

xctest:
	swift test

build:
	swift build

app:
	./Scripts/build-app.sh

dmg: app
	./Scripts/build-dmg.sh

run: app
	open "$(APP_BUNDLE)"

plugin-deps:
	@if [ ! -d plugin/node_modules ]; then \
		if [ -f plugin/package-lock.json ]; then npm --prefix plugin ci; else npm --prefix plugin install; fi; \
	fi
	@if [ ! -d plugin/ui/node_modules ]; then \
		if [ -f plugin/ui/package-lock.json ]; then npm --prefix plugin/ui ci; else npm --prefix plugin/ui install; fi; \
	fi

plugin: plugin-deps
	npm --prefix plugin run build:server
	npm --prefix plugin/ui run build

plugin-test: plugin-deps
	npm --prefix plugin run typecheck
	npm --prefix plugin test
	npm --prefix plugin/ui run typecheck
	npm --prefix plugin/ui test

clean:
	rm -rf .build build dist
