.PHONY: build test app run clean

build:
	swift build -c release

test:
	swift test

app: build
	scripts/make-app.sh

run: app
	pkill -x launchman || true
	sleep 1
	open dist/launchman.app

clean:
	rm -rf .build dist
