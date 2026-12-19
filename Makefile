APP_NAME      := Margin
BUNDLE_ID     := local.margin.notebook
APP_BUNDLE    := build/$(APP_NAME).app
BUILD_OUTPUTS := build/Margin.app build/PersonAI.app build/module-cache build/dmg-staging build/*.dmg
DOCS_OUTPUTS  := build/docs docs/.astro docs/public/audio docs/public/notebooks-assets docs/src/content/docs/notebooks docs/src/data/codebase-graph.json

LSREGISTER    := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

define stop_app
	@if pgrep -x "$(APP_NAME)" >/dev/null 2>&1; then \
		pkill -x "$(APP_NAME)" 2>/dev/null || true; \
		i=0; while pgrep -x "$(APP_NAME)" >/dev/null 2>&1 && [ $$i -lt 30 ]; do sleep 0.1; i=$$((i + 1)); done; \
		if pgrep -x "$(APP_NAME)" >/dev/null 2>&1; then pkill -9 -x "$(APP_NAME)" 2>/dev/null || true; sleep 0.1; fi; \
	fi
endef

define reset_onboarding_and_tcc
	@defaults delete "$(BUNDLE_ID)" hasSeenIntro 2>/dev/null || true
	@defaults delete "$(BUNDLE_ID)" hasCompletedSetup 2>/dev/null || true
	@defaults delete "$(BUNDLE_ID)" playIntroOnLaunch 2>/dev/null || true
	@if [ -d "$(APP_BUNDLE)" ] && [ -x "$(LSREGISTER)" ]; then \
		"$(LSREGISTER)" -f "$(APP_BUNDLE)" 2>/dev/null || true; \
	fi
	@tcc_ok=1; \
	for svc in All AudioCapture ScreenCapture Microphone; do \
		if ! tccutil reset "$$svc" "$(BUNDLE_ID)" >/dev/null 2>&1; then \
			tcc_ok=0; \
		fi; \
	done; \
	if [ "$$tcc_ok" -eq 0 ] && [ -d "$(APP_BUNDLE)" ]; then \
		echo "Warning: tccutil could not reset permissions for $(BUNDLE_ID)."; \
	elif [ "$$tcc_ok" -eq 0 ]; then \
		echo "Note: $(APP_BUNDLE) not present; build first if macOS permissions still need resetting."; \
	fi
endef

.PHONY: help build build-prod run test verify bundle docs docs-serve reset clean distclean

help:
	@echo "Margin build & dev commands:"
	@echo "  make build        Clean build outputs & compile Dev $(APP_BUNDLE) (keeps build/models/)"
	@echo "  make build-prod   Clean build outputs & compile optimized Release $(APP_BUNDLE)"
	@echo "  make run          Build (Dev) and launch $(APP_BUNDLE)"
	@echo "  make test         Run standalone test suite (pass TSAN=1 for Thread Sanitizer)"
	@echo "  make verify       Run full build, signing, test, TSan & leaks verification gate"
	@echo "  make bundle       Build Release app and package .dmg (pass BUNDLE_MODELS=1 for offline)"
	@echo "  make docs         Build Astro Starlight docs into build/docs/"
	@echo "  make docs-serve   Build and serve docs locally on port 4321"
	@echo "  make reset        Reset TCC permissions, launch intro & setup wizard, and relaunch $(APP_BUNDLE)"
	@echo "  make clean        Remove build & docs outputs, reset onboarding & TCC permissions (keeps build/models/)"
	@echo "  make distclean    Full clean including build/models/"

build:
	@rm -rf $(BUILD_OUTPUTS)
	BUILD_CONFIG=dev ./build.sh

build-prod:
	@rm -rf $(BUILD_OUTPUTS)
	BUILD_CONFIG=prod ./build.sh

run: build
	$(stop_app)
	open "$(APP_BUNDLE)"

test:
	./scripts/run_tests.sh

verify:
	./scripts/verify_audio.sh

bundle:
	BUILD_CONFIG=prod BUNDLE_MODELS=$${BUNDLE_MODELS:-0} ./scripts/create_dmg.sh

docs:
	sh ./scripts/build_docs.sh

docs-serve:
	sh ./scripts/build_docs.sh --serve

reset:
	$(stop_app)
	$(reset_onboarding_and_tcc)
	@echo "Reset TCC permissions, launch intro, and setup wizard flags."
	@if [ -d "$(APP_BUNDLE)" ]; then open "$(APP_BUNDLE)"; else echo "Run 'make run' to build and launch $(APP_BUNDLE)."; fi

clean:
	$(stop_app)
	$(reset_onboarding_and_tcc)
	rm -rf $(BUILD_OUTPUTS) $(DOCS_OUTPUTS)
	@echo "Cleaned build/docs outputs, reset onboarding & TCC permissions (kept build/models/)."

distclean: clean
	rm -rf build
	@echo "Removed build/ completely (including build/models/)."
