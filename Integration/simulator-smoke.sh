#!/bin/bash
set -euo pipefail
app=$1
bundle=com.huangenxu.myssh.preview
out="$RUNNER_TEMP/environment-test"
# The upstream environment test requires its own new directory.
diag="$RUNNER_TEMP/simulator-diagnostics"
mkdir -p "$diag"
sim=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; print(next(d["udid"] for r,ds in sorted(json.load(sys.stdin)["devices"].items(),reverse=True) if "iOS" in r for d in ds if d["name"].startswith("iPhone")))')
data=""
collect_failure() {
    rc=$?
    trap - EXIT
    if [[ "$rc" != 0 ]]; then
        echo "Simulator smoke failed at stage: $stage (exit $rc)" | tee "$diag/failure.log"
        xcrun simctl io "$sim" screenshot "$diag/screen.png" || true
        xcrun simctl spawn "$sim" log show --last 15m --style compact --predicate 'process == "a-Shell" OR eventMessage CONTAINS[c] "openURLContexts" OR eventMessage CONTAINS[c] "myssh-local" OR eventMessage CONTAINS[c] "Python"' > "$diag/runtime.log" 2>&1 || true
        if [[ -n "$data" && -d "$data/Documents" ]]; then
            ls -la "$data/Documents" > "$diag/documents.log"
            for receipt in preview2-command-probe.txt preview2-python-started.json preview2-runtime.json preview2-test.png; do
                if [[ -f "$data/Documents/$receipt" ]]; then cp "$data/Documents/$receipt" "$diag/"; fi
            done
            if [[ -f "$data/Documents/preview2-runtime.json" ]]; then cat "$data/Documents/preview2-runtime.json"; fi
        fi
    fi
    exit "$rc"
}
stage=boot
trap collect_failure EXIT
xcrun simctl boot "$sim"
xcrun simctl bootstatus "$sim" -b
stage=install
codesign --force --deep --sign - "$app"
xcrun simctl install "$sim" "$app"
xcrun simctl launch "$sim" "$bundle"
data=$(xcrun simctl get_app_container "$sim" "$bundle" data)
for i in {1..60}; do
    [[ -d "$data/Documents" ]] && break
    sleep 1
done
test -d "$data/Documents"
cp myssh/Integration/runtime-smoke.py "$data/Documents/preview2-smoke.py"
rm -f "$data/Documents/preview2-command-probe.txt" "$data/Documents/preview2-python-started.json" "$data/Documents/preview2-runtime.json" "$data/Documents/preview2-test.png"
# Use the actual application container, not a shell expansion of HOME.
send_command() {
    local encoded
    encoded=$(python3 -c 'import sys,urllib.parse; print("myssh-local:" + urllib.parse.quote(sys.argv[1], safe=""))' "$1")
    xcrun simctl openurl "$sim" "$encoded"
}
wait_file() {
    local path=$1 seconds=$2
    for ((i=0; i<seconds; i++)); do
        [[ -s "$path" ]] && return 0
        sleep 1
    done
    [[ -s "$path" ]]
}
sleep 5
stage=shell-command-probe
send_command "echo preview2-command-ok > \"$data/Documents/preview2-command-probe.txt\""
wait_file "$data/Documents/preview2-command-probe.txt" 60
test "$(cat "$data/Documents/preview2-command-probe.txt")" = preview2-command-ok
echo "Shell URL command executed successfully"
stage=python-startup
send_command "python3 \"$data/Documents/preview2-smoke.py\""
wait_file "$data/Documents/preview2-python-started.json" 120
cat "$data/Documents/preview2-python-started.json"
stage=python-import-and-render
wait_file "$data/Documents/preview2-runtime.json" 180
cat "$data/Documents/preview2-runtime.json"
python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["ok"]' "$data/Documents/preview2-runtime.json"
cp "$data/Documents/preview2-runtime.json" "$data/Documents/preview2-test.png" "$RUNNER_TEMP/"
stage=environment-and-ui
bash upstream/tests/command-environment-simulator.sh "$sim" "$app/Frameworks" "$RUNNER_TEMP/environment-test"
brew list xcodegen >/dev/null 2>&1 || brew install xcodegen
(
    cd myssh/Integration/UITest
    xcodegen generate
    xcodebuild -scheme Acceptance -destination "platform=iOS Simulator,id=$sim" -parallel-testing-enabled NO -resultBundlePath "$RUNNER_TEMP/Acceptance.xcresult" test
)
test "$(cat "$data/Documents/tab-session.txt")" = preview2
