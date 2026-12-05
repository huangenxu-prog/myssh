#!/bin/bash
set -euo pipefail
app=$1
bundle=com.huangenxu.myssh.preview
sim=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print(next(d["udid"] for r,ds in sorted(json.load(sys.stdin)["devices"].items(),reverse=True) if "iOS" in r for d in ds if d["name"].startswith("iPhone")))')
xcrun simctl boot "$sim"
xcrun simctl bootstatus "$sim" -b
codesign --force --deep --sign - "$app"
xcrun simctl install "$sim" "$app"
xcrun simctl launch "$sim" "$bundle"
data=$(xcrun simctl get_app_container "$sim" "$bundle" data)
cp myssh/Integration/runtime-smoke.py "$data/Documents/preview2-smoke.py"
# Wait for the interactive scene before invoking its existing URL handler.
sleep 5
xcrun simctl openurl "$sim" 'myssh-local:python3%20~/Documents/preview2-smoke.py'
for i in {1..180}; do
    [[ -s "$data/Documents/preview2-runtime.json" ]] && break
    sleep 1
done
cat "$data/Documents/preview2-runtime.json"
python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["ok"]' "$data/Documents/preview2-runtime.json"
cp "$data/Documents/preview2-runtime.json" "$data/Documents/preview2-test.png" "$RUNNER_TEMP/"
bash upstream/tests/command-environment-simulator.sh "$sim" "$app/Frameworks" "$RUNNER_TEMP/environment-test"
brew list xcodegen >/dev/null 2>&1 || brew install xcodegen
(
    cd myssh/Integration/UITest
    xcodegen generate
    xcodebuild -scheme Acceptance -destination "platform=iOS Simulator,id=$sim" -parallel-testing-enabled NO -resultBundlePath "$RUNNER_TEMP/Acceptance.xcresult" test
)
test "$(cat "$data/Documents/tab-session.txt")" = preview2
