.PHONY: test xctest build app dmg run clean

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

clean:
	rm -rf .build build dist
