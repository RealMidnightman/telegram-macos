#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
unset LOOM_STICKY_MIXED_WORK LOOM_SCREEN_DIRECT_KEYS LOOM_SCREEN_OVERLAY LOOM_EXPECT_STICKY_FAST LOOM_DISTANCE_FILTER_ENABLED LOOM_EXPECT_DISTANCE_SPECIALIZATION
D="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
W="$(mktemp -d "${RUNNER_TEMP:?}/loom-sticky.XXXXXXXX")"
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
git fetch --depth=1 origin d7aec7f21fb2b16c8952b6e7b8e6100f3fc25c64
git checkout --detach FETCH_HEAD
test "$(git rev-parse HEAD)" = d7aec7f21fb2b16c8952b6e7b8e6100f3fc25c64
test -z "$(git status --porcelain)"
cat <<'HASH' | sha256sum -c -
42fceab99ec7d549c39c987edfd6a2de79c1b45abe67032c0ed216e6701d1338  Sources/LoomCore/Runtime.swift
4af0e5143b8aef35cc2ebdafbf2882ad1b81ed3d6883262ffd8352e70f1af137  Sources/LoomCore/ListOps.swift
HASH
cat <<'HASH' | sha256sum -c -
e603afc528eececa57ef1590b79b5f48aa2ad52e1b057968d905b18d5b815a3c  Benchmarks/LoomLayoutBench/Scenes/Scenarios/chat-fling-live.loom
0812b1f356e42872c38e810cbdf56160aa889d8e3a4a079009ad86b31ddaf948  Benchmarks/LoomLayoutBench/Scenes/Scenarios/emoji-picker-fling.loom
HASH
(
  cd "$D"
  cat <<'HASH' | sha256sum -c -
672b1cf452f26cb4e5120378200015f202455dd4a0de16a52434cbf3308a85a0  sticky-production-rebased.patch
a80f288b872827992a71a83cd8f37fe308bad156bd7c410aff0c68eb3ee6d467  sticky-regressions-rebased.patch
HASH
)
git ls-files -z Sources Benchmarks | xargs -0 sha256sum > "$OUT/base-source-scenes.sha256"
git apply --check "$D/sticky-production-rebased.patch" "$D/sticky-regressions-rebased.patch"
cp "$D/Package.focused.swift" Package.swift
mkdir FocusTests
cp "$D/LocalStickyPatchTimingTests.swift" FocusTests/
cp Tests/LoomTests/{FixedMeasurer,StickyNeighbourTests}.swift FocusTests/
cp Benchmarks/LoomLayoutBench/Scenes/{SeededData,SeededRandom}.swift FocusTests/
sed -n '/^@@/,$s/^+//p' "$D/sticky-regressions-rebased.patch" > FocusTests/StickyPatchFieldTests.swift
cat <<'HASH' | tee "$OUT/focus.sha256" | sha256sum -c -
9e606c0031a871987f6a827617314b8f485c6db5e20b5c06aa0ed815def2f82f  Package.swift
80beac11071a1cbb8ec2fc04c2d5d456410f495b839afd907a9f3bf9986e3b3b  FocusTests/FixedMeasurer.swift
29e05262e21de7106f4bd946f5ed2cfd0d7583b602d405673585dbea0bd2c1d3  FocusTests/LocalStickyPatchTimingTests.swift
6af8e09046ede85256efed6e206845493a978a587ee8de8c9d424a6421c064a7  FocusTests/SeededData.swift
0c86ff7aec65303d36e80d3ed6a2b2a6f9dbbb89d4950ba8886f5502bdffc98f  FocusTests/SeededRandom.swift
5bfefc8aa54b72c8bbf59ec5260c8631b577b1ea616b11403cd0e7dc8ddc4ea7  FocusTests/StickyNeighbourTests.swift
6f3a0c0326460c260860d1705cbfaccc931e85e659d97fe28845668e51dd222c  FocusTests/StickyPatchFieldTests.swift
HASH
export LOOM_SCENE_PATH="$W/loom/Benchmarks/LoomLayoutBench/Scenes/Scenarios"
: "${LOOM_SCENE_PATH:?}"
echo 'BASELINE focused tests and timing'
LOOM_STICKY_SAMPLES=12 swift test -c release --jobs 2 --filter 'LocalStickyPatchTimingTests|StickyNeighbourTests' 2>&1 | tee "$OUT/baseline-build-tests.log"
strip --strip-debug -o "$W/baseline.xctest" .build/release/LoomPackageTests.xctest
sha256sum "$W/baseline.xctest"
set +e
"$W/baseline.xctest" LoomTests.StickyPatchFieldTests > "$OUT/baseline-clean-regressions.log" 2>&1
status=$?
set -e
cat "$OUT/baseline-clean-regressions.log"
test "$status" = 1
test "$(grep -c 'XCTAssertLessThan failed' "$OUT/baseline-clean-regressions.log")" = 2
grep -q 'testUnrelatedDirectHeaderPatchesAndStructuralFallback.*failed' "$OUT/baseline-clean-regressions.log"
grep -q 'testNeighbourHeadersAfterUnrelatedAndPrecedingFieldEdits.*failed' "$OUT/baseline-clean-regressions.log"
grep -q 'Executed 6 tests, with 2 failures (0 unexpected)' "$OUT/baseline-clean-regressions.log"
test "$(df -Pk "$W" | tail -1 | awk '{print $4}')" -gt 2500000
git apply "$D/sticky-production-rebased.patch" "$D/sticky-regressions-rebased.patch"
test "$(git diff --name-only -- Sources Benchmarks)" = "$(printf 'Sources/LoomCore/ListOps.swift\nSources/LoomCore/Runtime.swift')"
grep -vE 'Sources/LoomCore/(Runtime|ListOps).swift$' "$OUT/base-source-scenes.sha256" | sha256sum -c - > "$OUT/candidate-unchanged-check.txt"
echo 'All non-target tracked Sources and Benchmarks files match baseline hashes.'
sha256sum -c "$OUT/focus.sha256"
cat <<'HASH' | sha256sum -c -
f7e75bdbab459b234b6d1ff9d876f02ddb9e9b83d535ba7c33b8204820712904  Sources/LoomCore/Runtime.swift
ec52c557568acff8fd59bd396a703748f6b1af74c6df57d519d188efc652dec5  Sources/LoomCore/ListOps.swift
6f3a0c0326460c260860d1705cbfaccc931e85e659d97fe28845668e51dd222c  Tests/LoomTests/StickyPatchFieldTests.swift
HASH
cmp Tests/LoomTests/StickyPatchFieldTests.swift FocusTests/StickyPatchFieldTests.swift
echo 'CANDIDATE focused tests and timing, six clean regression tests included'
LOOM_EXPECT_STICKY_FAST=1 LOOM_STICKY_SAMPLES=12 swift test -c release --jobs 2 --filter 'LocalStickyPatchTimingTests|StickyNeighbourTests|StickyPatchFieldTests' 2>&1 | tee "$OUT/candidate-build-tests.log"
strip --strip-debug -o "$W/candidate.xctest" .build/release/LoomPackageTests.xctest
sha256sum "$W/candidate.xctest"
unset LOOM_EXPECT_STICKY_FAST
export LOOM_STICKY_SAMPLES=30
: > "$OUT/paired-baseline.log"
: > "$OUT/paired-candidate.log"
index=0
for kind in baseline candidate candidate baseline candidate baseline baseline candidate; do
  index=$((index+1))
  echo "ABBA/BAAB block $index $kind"
  "$W/$kind.xctest" LoomTests.LocalStickyPatchTimingTests 2>&1 | tee "$OUT/paired-$index-$kind.log"
  cat "$OUT/paired-$index-$kind.log" >> "$OUT/paired-$kind.log"
done
python3 "$D/compare.py" "$OUT/paired-baseline.log" "$OUT/paired-candidate.log"

echo 'Separate structural mixed work diagnostic (not timing evidence)'
for kind in baseline candidate; do
  LOOM_STICKY_MIXED_WORK=1 LOOM_STICKY_SAMPLES=3 "$W/$kind.xctest" LoomTests.LocalStickyPatchTimingTests/testOfficialChatFlingStickyPatchTiming 2>&1 | tee "$OUT/mixed-work-$kind.log"
  sed -n 's/.*STICKY_CHAT_MIXED_WORK [0-9][0-9]* //p' "$OUT/mixed-work-$kind.log" > "$OUT/mixed-work-$kind.txt"
  test "$(wc -l < "$OUT/mixed-work-$kind.txt")" = 3
done
cmp "$OUT/mixed-work-baseline.txt" "$OUT/mixed-work-candidate.txt"
echo 'Structural mixed frame VM work/evaluations and batch size/stride: exact match'
cat "$OUT/mixed-work-candidate.txt"
