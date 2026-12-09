.PHONY: ci
ci:
	git diff --cached --check "$$(git hash-object -t tree /dev/null)"
	@for script in Scripts/*.sh; do bash -n "$$script" || exit 1; done
	@for script in Sources/RouteMenu/Resources/*.sh; do sh -n "$$script" || exit 1; done

.PHONY: ci-macos
ci-macos:
	swift test
	Scripts/build-app.sh
	lipo dist/RouteMenu.app/Contents/MacOS/RouteMenu -verify_arch arm64
	lipo dist/RouteMenu.app/Contents/MacOS/RouteMenu -verify_arch x86_64
