#!/bin/bash
# Run the same zero-argument XCTestCase methods with the macOS Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/route-menu-tests.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
swift build --build-system native --scratch-path .build/clt-tests --target RouteMenu -Xswiftc -enable-testing
bin=$(swift build --build-system native --scratch-path .build/clt-tests --show-bin-path)

swiftc -swift-version 5 -emit-library -emit-module -module-name XCTest Tests/CLTRunner/Assertions.swift \
    -emit-module-path "$scratch/XCTest.swiftmodule" -o "$scratch/libCLTXCTest.dylib" \
    -Xlinker -install_name -Xlinker @rpath/libCLTXCTest.dylib

python3 - "$scratch/RunTests.swift" <<'PY'
import pathlib, re, sys
suite = []
for path in sorted(pathlib.Path('Tests/RouteMenuTests').glob('*.swift')):
    test_class = None
    for line in path.read_text().splitlines():
        declaration = re.search(r'\bclass\s+(\w+)\s*:\s*XCTestCase\b', line)
        if declaration:
            test_class = declaration[1]
        if re.search(r'\bfunc\s+test\w*\s*\(', line):
            method = re.search(r'\bfunc\s+(test\w*)\s*\(\s*\)\s*(async\s*)?(throws\s*)?\{', line)
            if not test_class or not method:
                sys.exit(f'{path}: cannot discover test: {line.strip()}')
            name, asynchronous, throwing = method.groups()
            call = ('try ' if throwing else '') + ('await ' if asynchronous else '') + f'{test_class}().{name}()'
            suite.append((f'{test_class}.{name}', call))
if not suite:
    sys.exit('No tests found')
out = ['import Foundation', 'import XCTest', '@main struct RunTests { @MainActor static func main() async {']
for name, call in suite:
    out.append(f'print("{name}")')
    if call.startswith('try '):
        out.append(f'do {{ {call} }} catch {{ XCTFail("{name}: " + String(describing: error)) }}')
    else:
        out.append(call)
out += [f'print("{len(suite)} tests, \\(CLTTestResult.failures) failures")',
        'if CLTTestResult.failures != 0 { exit(1) }', '}}']
pathlib.Path(sys.argv[1]).write_text('\n'.join(out))
PY
swiftc -swift-version 5 -parse-as-library -I "$bin/Modules" -I "$scratch" -L "$scratch" \
    -lCLTXCTest -Xlinker -rpath -Xlinker "$scratch" "$bin"/RouteMenu.build/*.o \
    Tests/RouteMenuTests/*.swift "$scratch/RunTests.swift" -o "$scratch/run-tests"
"$scratch/run-tests"
