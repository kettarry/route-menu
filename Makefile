.PHONY: ci
ci:
	git diff --cached --check "$$(git hash-object -t tree /dev/null)"
	@for script in Scripts/*.sh; do bash -n "$$script" || exit 1; done
	@for script in Sources/RouteMenu/Resources/*.sh; do sh -n "$$script" || exit 1; done

# Use 'make check-macos TEST_COMMAND="swift test"' with full Xcode.
TEST_COMMAND ?= Scripts/test-clt.sh
.PHONY: check-macos
check-macos:
	$(TEST_COMMAND)
	Scripts/build-app.sh
	test "$$(lipo -archs dist/RouteMenu.app/Contents/MacOS/RouteMenu)" = arm64
	codesign --verify --deep --strict dist/RouteMenu.app
