.PHONY: all app client clean run deploy export stitch sync release test-swift test-runtime

all: app client

app:
	@echo "Building Android App..."
	cd allcode/LinkToMac-Android && ./gradlew assembleDebug

client:
	@echo "Building Native Client..."
	mkdir -p native-client/build
	cd native-client/build && cmake .. -DCMAKE_BUILD_TYPE=Release && cmake --build . --parallel

deploy: app
	@echo "Installing Android App to device..."
	adb install -r allcode/LinkToMac-Android/app/build/outputs/apk/debug/app-debug.apk

run: client
	@echo "Starting LinktoMac..."
	PYTHONPATH=$$(pwd)/orchestrator python3 -m linktomac.cli

test-swift:
	@echo "Running Swift-side test suites (parser regression + adversarial tunnel)..."
	bash scripts/run_swift_tests.sh

test-runtime:
	@echo "Running LIVE runtime integration against the installed Mac app..."
	python3 tests/runtime/test_mac_app_runtime.py

clean:
	cd allcode/LinkToMac-Android && ./gradlew clean
	rm -rf native-client/build build dist

export:
	python3 scripts/export_all_code.py

stitch:
	python3 scripts/stitch_allcode.py

sync:
	python3 scripts/update_allcode_bundles.py

release:
	bash scripts/make_release.sh
