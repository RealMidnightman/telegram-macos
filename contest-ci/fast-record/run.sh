#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
unset LOOM_STATIC_PRUNE_ENABLED LOOM_STATIC_PRUNE_COUNTING LOOM_FAST_RECORD_ENABLED LOOM_FAST_RECORD_COUNTING LOOM_PRUNE_PROOF LOOM_PRUNE_FRAMES LOOM_PRUNE_SAMPLES LOOM_SCENE_PATH LOOM_DISTANCE_FILTER_ENABLED LOOM_EXPECT_DISTANCE_SPECIALIZATION LOOM_SCREEN_DIRECT_KEYS LOOM_SCREEN_OVERLAY LOOM_EXPECT_STICKY_FAST
D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
(cd "$D"; sha256sum -c input.sha256)
W="$(mktemp -d "${RUNNER_TEMP:?}/loom-fast-record.XXXXXXXX")"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/toolchain" "$W/loom" "$W/logs"
OUT="$W/logs"
df -h "$W"
test "$(df -Pk "$W" | tail -1 | awk '{print $4}')" -gt 6500000
cd "$W/toolchain"
archive=swift-6.2.3-RELEASE-ubuntu24.04.tar.gz
url="https://download.swift.org/swift-6.2.3-release/ubuntu2404/swift-6.2.3-RELEASE/$archive"
curl --fail --silent --show-error --location --retry 2 --connect-timeout 20 --max-time 180 "$url" -o "$archive"
printf '%s  %s\n' 3e0b8eaf9210131a1756e6a1a9e9103bac83609a0ae604d6f2e791053f98f115 "$archive" | sha256sum -c -
curl --fail --silent --show-error --location --retry 2 --connect-timeout 20 --max-time 60 "$url.sig" -o "$archive.sig"
curl --fail --silent --show-error --location --retry 2 --compressed --connect-timeout 20 --max-time 60 https://www.swift.org/keys/all-keys.asc -o keys.raw
if gzip -t keys.raw >/dev/null 2>&1; then gzip -dc keys.raw > keys.asc; else cp keys.raw keys.asc; fi
mkdir -m700 gnupg
gpg --homedir "$PWD/gnupg" --batch --import keys.asc
gpg --homedir "$PWD/gnupg" --batch --status-fd 1 --verify "$archive.sig" "$archive" 2>&1 | tee "$OUT/swift-signature.log"
grep -q '^\[GNUPG:\] VALIDSIG 52BB7E3DE28A71BE22EC05FFEF80A866B47A981F ' "$OUT/swift-signature.log"
tar -xzf "$archive"
rm "$archive"
export PATH="$PWD/swift-6.2.3-RELEASE-ubuntu24.04/usr/bin:$PATH"
swift --version | tee "$OUT/swift-version.txt"
grep -q '^Swift version 6.2.3 (swift-6.2.3-RELEASE)' "$OUT/swift-version.txt"
cd "$W/loom"
git init --quiet
git remote add origin https://github.com/TelegramMessenger/Loom.git
git fetch --depth=1 origin 572c8dce578a325b226fd2760e0b9589374b6e61
git checkout --detach FETCH_HEAD
test "$(git rev-parse HEAD)" = 572c8dce578a325b226fd2760e0b9589374b6e61
test -z "$(git status --porcelain)"
git rev-parse HEAD
cat <<'HASH' | sha256sum -c -
42fceab99ec7d549c39c987edfd6a2de79c1b45abe67032c0ed216e6701d1338  Sources/LoomCore/Runtime.swift
9eec276489acf5ff527fe1cd7649779c99ca54d152d74c90fe67935476c9fd4c  Sources/LoomCore/Expr.swift
ec51af3356741f4423529f6538692ca851254f42ef249b898134f4bc27bd5519  Sources/LoomCore/ReadFlow.swift
8f99aeb700114e0e5f3f251dce3deafacab6220a78084f40f941eaa7e01e8b30  Benchmarks/LoomLayoutBench/Scenes/ChatScenarios.swift
536cc47a678ae6a70d3b5940bd24a3673c71f29fb25e6ef878846183fb7285e6  Benchmarks/LoomLayoutBench/Scenes/Scenarios/kit.loom
dae70f201e1609b90f4d2d6b34b9921cf3e8669cf892242f0b7e89da3b3d5c07  Benchmarks/LoomLayoutBench/Scenes/Scenarios/voice-playback.loom
6af8e09046ede85256efed6e206845493a978a587ee8de8c9d424a6421c064a7  Benchmarks/LoomLayoutBench/Scenes/SeededData.swift
0c86ff7aec65303d36e80d3ed6a2b2a6f9dbbb89d4950ba8886f5502bdffc98f  Benchmarks/LoomLayoutBench/Scenes/SeededRandom.swift
HASH
git ls-files -z Sources Benchmarks | xargs -0 sha256sum > "$OUT/base-source-scenes.sha256"
git apply --check "$D/fast-record-operand.patch"
git apply "$D/fast-record-operand.patch"
printf '%s  %s\n' b9cb28129421f53edfe5e94e80136d065da3274af0f7ce7ff1a7a9f7678ab732 Sources/LoomCore/Runtime.swift | sha256sum -c -
git apply --check "$D/local-only-instrumentation.patch"
git apply "$D/local-only-instrumentation.patch"
printf '%s  %s\n' c25940efef0d0c560e9c9f2bbbd0e51504f569f322efac26a055fc08adc36b52 Sources/LoomCore/Runtime.swift | sha256sum -c -
grep -v 'Sources/LoomCore/Runtime.swift$' "$OUT/base-source-scenes.sha256" | sha256sum -c --quiet
cp "$D/Package.focused.swift" Package.swift
mkdir FocusTests
cp "$D/FastRecordOperandEquivalenceTests.swift" "$D/LocalVoiceFastRecordTests.swift" FocusTests/
cp Benchmarks/LoomLayoutBench/Scenes/{SeededData,SeededRandom}.swift FocusTests/
sha256sum Package.swift FocusTests/*.swift Sources/LoomCore/Runtime.swift | tee "$OUT/screen-config.sha256"
swift test -c release --list-tests --jobs 3 2>&1 | tee "$OUT/build.log"
BIN="$W/loom/.build/release/LoomPackageTests.xctest"
test -x "$BIN"
sha256sum "$BIN"
for mode in 0 1; do
    LOOM_FAST_RECORD_ENABLED="$mode" LOOM_FAST_RECORD_COUNTING=0 "$BIN" LoomTests.FastRecordOperandEquivalenceTests 2>&1 | tee "$OUT/equivalence-$mode.log"
    grep -q '^FAST_RECORD_EQUIVALENCE contexts=2772 fast=22422708 genericFallback=16632$' "$OUT/equivalence-$mode.log"
done
SCENES="$W/loom/Benchmarks/LoomLayoutBench/Scenes/Scenarios"
for frames in 240 480; do
    python3 "$D/run-fast-record-screen.py" --binary "$BIN" --scenes "$SCENES" --out "$OUT/proof-$frames" --proof --frames "$frames"
done
python3 "$D/run-fast-record-screen.py" --binary "$BIN" --scenes "$SCENES" --out "$OUT/timing-balanced" --frames 480 --samples 12 --pairs 8
python3 "$D/run-fast-record-screen.py" --binary "$BIN" --scenes "$SCENES" --out "$OUT/timing-repeat" --frames 480 --samples 12 --pairs 8 --reverse-first
grep -v 'Sources/LoomCore/Runtime.swift$' "$OUT/base-source-scenes.sha256" | sha256sum -c --quiet
sha256sum -c "$OUT/screen-config.sha256"
echo "All source/fixture/config hashes and semantic proofs matched; no performance or official score threshold implied."
