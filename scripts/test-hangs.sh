#!/bin/sh
# Standalone regressions: no model, microphone, accessibility grant or live app.
set -eu
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d /tmp/giga-regression.XXXXXXXX)
cleanup() {
    case "$test_dir" in /tmp/giga-regression.????????) rm -rf -- "$test_dir" ;; esac
}
trap cleanup EXIT HUP INT TERM
for optimization in debug optimized; do
    flags=""
    [ "$optimization" = debug ] || flags="-O"
    swiftc $flags -parse-as-library swift/RecordingStart.swift scripts/test-recording-start.swift -o "$test_dir/start"
    "$test_dir/start"
    swiftc $flags -parse-as-library swift/Clipboard.swift scripts/test-clipboard.swift -o "$test_dir/clipboard"
    "$test_dir/clipboard"
    swiftc $flags -parse-as-library swift/Mic.swift scripts/test-mic-lifecycle.swift -o "$test_dir/mic"
    "$test_dir/mic"
    swiftc $flags -parse-as-library swift/Audio.swift scripts/test-early-chunks.swift -o "$test_dir/early-chunks"
    "$test_dir/early-chunks"
    swiftc $flags -parse-as-library swift/BrainCheck.swift scripts/test-brain-check.swift -o "$test_dir/brain-check"
    "$test_dir/brain-check"
    swiftc $flags -parse-as-library swift/LiveTyping.swift scripts/test-live-typing.swift -o "$test_dir/live"
    "$test_dir/live"
    swiftc $flags -parse-as-library swift/WavePanel.swift swift/LiveCaption.swift scripts/test-ax-budget.swift -o "$test_dir/ax"
    "$test_dir/ax"
    swiftc $flags -parse-as-library swift/Dictionary.swift swift/TextCut.swift swift/Hesitations.swift swift/WordForms.swift scripts/test-dictionary.swift -o "$test_dir/dictionary"
    "$test_dir/dictionary"
    swiftc $flags -parse-as-library swift/Dictionary.swift swift/TextCut.swift swift/CommandSocket.swift cli/DictCommand.swift cli/pisar-cli.swift \
        -o "$test_dir/pisar-cli"
    mkdir "$test_dir/dict-$optimization"
    sh scripts/test-pisar-cli-dict.sh "$test_dir/pisar-cli" "$test_dir/dict-$optimization"
    swiftc $flags -parse-as-library swift/CommandSocket.swift scripts/test-command-socket.swift -o "$test_dir/socket-server"
    mkdir "$test_dir/socket-$optimization"
    sh scripts/test-command-socket.sh "$test_dir/socket-server" "$test_dir/pisar-cli" "$test_dir/socket-$optimization"
done
git diff --check
git diff | shasum -a 256
