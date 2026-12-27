# Developer entry points. Run `make help` for the list.

PROJECT  := Jimmy.xcodeproj
SCHEME   := Jimmy
ARCHIVES := build/archives
DERIVED  := build/DerivedData
SIM      ?= iPhone 17 Pro
# CI and local builds skip signing; archives are signed with the team in Config/Signing.xcconfig.
UNSIGNED := CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
XCB      := xcodebuild -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(DERIVED) -quiet

.DEFAULT_GOAL := help
.PHONY: help bootstrap project kit build watch test bench run screenshots archive clean

help: ## List the available targets
	@awk 'BEGIN {FS = ":.*## "} /^[a-z-]+:.*## / {printf "  %-10s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

bootstrap: ## Check the toolchain, install XcodeGen if missing, generate the project
	@xcodebuild -version | head -1
	@command -v xcodegen >/dev/null || brew install xcodegen
	@$(MAKE) --no-print-directory project

project: ## Generate Jimmy.xcodeproj from project.yml
	Tools/stage-suite-theme
	xcodegen generate --quiet

kit: ## Run the JimmyKit package tests
	swift test --package-path Packages/JimmyKit

build: project ## Build the app for the simulator (unsigned)
	$(XCB) -destination 'generic/platform=iOS Simulator' $(UNSIGNED) build

watch: project ## Build the watch app alone for the simulator (unsigned)
	xcodebuild -project $(PROJECT) -scheme JimmyWatch -derivedDataPath $(DERIVED) -quiet \
		-destination 'generic/platform=watchOS Simulator' $(UNSIGNED) build

test: project ## Run the unit tests on $(SIM) (override with SIM="...")
	$(XCB) -destination 'platform=iOS Simulator,name=$(SIM)' $(UNSIGNED) test

PART ?= app
bench: project ## Measure speed on $(SIM), optimized: PART=app or PART=package (docs/performance.md)
	Tools/bench "$(SIM)" "$(PART)"

run: ## Build, install, launch, and screenshot Jimmy in the simulator
	./scripts/run_in_simulator.sh

screenshots: ## Seed the -demoLibrary demo data and capture docs/screenshots/ (light + dark)
	./Tools/screenshots.sh

archive: project ## Signed Release archive for App Store Connect, in build/archives
	xcodebuild archive -project $(PROJECT) -scheme $(SCHEME) -configuration Release \
		-destination 'generic/platform=iOS' -archivePath $(ARCHIVES)/Jimmy.xcarchive -allowProvisioningUpdates

clean: ## Remove build output
	rm -rf "$(DERIVED)" Packages/JimmyKit/.build
