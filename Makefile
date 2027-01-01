.PHONY: all android macos clean release test-swift test-runtime

all: android macos

android:
	@echo "Building Android Companion App..."
	cd allcode/LinkToMac-Android && ./gradlew assembleCompanionDebug

macos:
	@echo "Building macOS SwiftUI App..."
	cd allcode/LinkToMac-macOS && bash build_mac_app.sh

test-swift:
	@echo "Running Swift-side test suites..."
	bash scripts/run_swift_tests.sh

test-runtime:
	@echo "Running LIVE runtime integration against the installed Mac app..."
	python3 tests/runtime/test_mac_app_runtime.py

clean:
	cd allcode/LinkToMac-Android && ./gradlew clean
	rm -rf allcode/LinkToMac-macOS/.build allcode/LinkToMac-macOS/build release dist

release:
	bash scripts/make_release.sh
