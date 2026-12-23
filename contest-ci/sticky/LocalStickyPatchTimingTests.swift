import Foundation
import XCTest
@testable import LoomCompiler
@testable import LoomCore

// CPU-only official-scene replay. Documents, data seeds, list sizes, patch
// values, order + frame cadence and viewport come from LoomLayoutBench.
// Scroll physics, compositor work and animation commits are not measured.
final class LocalStickyPatchTimingTests: XCTestCase {
    private final class Measurer: TextMeasurer {
        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize {
            let w = CGFloat(element.style.text.count * 7)
            if maxWidth.isFinite, maxWidth > 0, w > maxWidth {
                return CGSize(width: maxWidth, height: 16 * (w / maxWidth).rounded(.up))
            }
            return CGSize(width: w, height: 16)
        }
        func imageSize(_ element: Element) -> CGSize { CGSize(width: 30, height: 40) }
    }

    private func officialDocument(_ name: String) throws -> Document {
        let path = ProcessInfo.processInfo.environment["LOOM_SCENE_PATH"]
            ?? "/workspace/scratch/20ec6f2df357/telegram-contest/Loom/Benchmarks/LoomLayoutBench/Scenes/Scenarios"
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let file = folder.appendingPathComponent(name + ".loom")
        return try LoomCompiler.compile(String(contentsOf: file, encoding: .utf8), modules: { path, _ in
            let module = folder.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
            return LoomModuleSource(id: module.path, text: try String(contentsOf: module, encoding: .utf8))
        }, sourceID: file.path)
    }

    private func runtime(_ doc: Document, items: [Value], slot: String = "items", size: CGSize = CGSize(width: 320, height: 480),
                         environment: LoomEnvironment? = nil) throws -> (LoomRuntime, LayoutEngine, Element) {
        let rt = LoomRuntime(document: doc, environment: environment, initialState: [slot: .list(items)], trust: .app)
        _ = rt.flush()
        let engine = LayoutEngine(measurer: Measurer())
        engine.layout(rt.root, in: size)
        let row = try XCTUnwrap(rt.lazyForEaches.first)
        XCTAssertTrue(row.offsetsValid)
        return (rt, engine, row)
    }

    private func field(_ item: Value, _ name: String) -> Value { VM.field(item, name) }
    private func record(_ key: Int, _ day: String, _ header: Bool = false) -> Value {
        .record(["id": .int(key), "day": .string(day), "header": .bool(header), "bounce": .int(0), "progress": .int(0)])
    }

    func testUnrelatedDirectHeaderPatchesAndStructuralFallback() throws {
        let doc = try LoomCompiler.compile("""
        state items = []
        ScrollView {
            LazyGrid(columns: 8, spacing: 4, cellHeight: 44) {
                for item in items key item.id {
                    if item.header { Text(item.day).section().sticky() }
                    else { Text(item.bounce) }
                }
            }
        }
        """)
        let items = (0..<1000).map { record($0, "d\($0)", $0 % 50 == 0) }
        let (rt, engine, list) = try runtime(doc, items: items)
        let expected = Array(stride(from: 0, to: 1000, by: 50))
        XCTAssertEqual(list.stickyRows, expected)
        let before = rt.stats.evaluations
        XCTAssertTrue(rt.applyListOps("items", [
            .patch(key: .int(749), fields: ["bounce": .int(1)], at: 749),
            .patch(key: .int(750), fields: ["progress": .int(4)], at: 750),
            .patch(key: .int(751), fields: ["bounce": .int(5), "progress": .int(1)], at: 751),
        ]))
        _ = rt.flush()
        print("STICKY_DIRECT_UNRELATED_EVALS", rt.stats.evaluations - before)
        if ProcessInfo.processInfo.environment["LOOM_EXPECT_STICKY_FAST"] == "1" {
            XCTAssertLessThan(rt.stats.evaluations - before, 5)
        }
        XCTAssertEqual(list.stickyRows, expected)
        XCTAssertEqual(list.sectionRows, expected)
        engine.layout(rt.root, in: CGSize(width: 320, height: 480))
        // One same-field change in a batch must take the existing path.
        XCTAssertTrue(rt.applyListOps("items", [
            .patch(key: .int(750), fields: ["header": .bool(false)], at: 750),
            .patch(key: .int(751), fields: ["header": .bool(true), "bounce": .int(7)], at: 751),
        ]))
        _ = rt.flush()
        engine.layout(rt.root, in: CGSize(width: 320, height: 480))
        let replaced = expected.map { $0 == 750 ? 751 : $0 }
        XCTAssertEqual(list.stickyRows, replaced)
        XCTAssertTrue(rt.applyListOps("items", [
            .insert(at: 740, record: record(2000, "inserted", true)),
            .patch(key: .int(900), fields: ["bounce": .int(10)], at: 901),
        ]))
        _ = rt.flush()
        engine.layout(rt.root, in: CGSize(width: 320, height: 480))
        let inserted = (replaced.map { $0 >= 740 ? $0 + 1 : $0 } + [740]).sorted()
        XCTAssertEqual(list.stickyRows, inserted)
        XCTAssertTrue(rt.applyListOps("items", [.remove(key: .int(2000), at: 740)]))
        _ = rt.flush()
        XCTAssertEqual(list.stickyRows, replaced)
    }

    func testMixedPendingPatchAndWholeRecordUpdateRetainsHeaderEvaluation() throws {
        let doc = try LoomCompiler.compile("""
        state items = []
        ScrollView { List { for item in items key item.id {
            if item.header { Text("header").sticky() }
            Rect().frame(height: 30)
        } } }
        """)
        let items = (0..<1000).map { record($0, "d\($0)", $0 == 800) }
        let (rt, _, list) = try runtime(doc, items: items)
        let before = rt.stats.evaluations
        XCTAssertTrue(rt.applyListOps("items", [.patch(key: .int(799), fields: ["bounce": .int(1)], at: 799)]))
        let replacement = Value.record(["id": .int(800), "day": .string("d800"), "header": .bool(true), "bounce": .int(2), "progress": .int(0)])
        XCTAssertTrue(rt.applyListOps("items", [.update(key: .int(800), record: replacement, at: 800)]))
        _ = rt.flush()
        XCTAssertEqual(list.stickyRows, [800])
        XCTAssertGreaterThan(rt.stats.evaluations - before, 0, "mixed batch retains general header evaluation")
    }

    func testWholeValueReplacementAndOtherSlotInputsStayOnFallback() throws {
        let direct = try LoomCompiler.compile("""
        state items = []
        ScrollView { List { for item in items key item.id {
            if item.header { Text("header").sticky() }
            Rect().frame(height: 30)
        } } }
        """)
        let items = (0..<100).map { record($0, "d\($0)", $0 == 80) }
        let (rt, _, list) = try runtime(direct, items: items)
        XCTAssertEqual(list.stickyRows, [80])
        // A whole-value replacement may have no changed-field metadata.
        XCTAssertTrue(rt.applyListOps("items", [.update(key: .int(80), record: .string("replacement"), at: 80)]))
        _ = rt.flush()
        XCTAssertEqual(list.stickyRows ?? [], [])

        let dynamic = try LoomCompiler.compile("""
        state items = []
        state enabled = true
        ScrollView { List { for item in items key item.id {
            if item.header && enabled { Text("header").sticky() }
            Rect().frame(height: 30)
        } } }
        """)
        let (live, _, dynamicList) = try runtime(dynamic, items: items)
        XCTAssertEqual(dynamicList.stickyRows, [80])
        live.set("enabled", .bool(false))
        XCTAssertTrue(live.applyListOps("items", [.patch(key: .int(80), fields: ["bounce": .int(1)], at: 80)]))
        _ = live.flush()
        XCTAssertEqual(dynamicList.stickyRows ?? [], [])
    }

    func testFixedStickyClassificationAndSectionOnlyAcrossPendingPatches() throws {
        let source = """
        state items = []
        ScrollView { List { for item in items key item.id {
            if item.header { Text("header").sticky(item.mode) }
            Rect().frame(height: 30)
        } } }
        """
        let doc = try LoomCompiler.compile(source)
        let items: [Value] = (0..<1000).map { i in
            .record(["id": .int(i), "header": .bool(i == 800), "mode": .string("fixed"), "bounce": .int(0)])
        }
        let (rt, engine, list) = try runtime(doc, items: items)
        XCTAssertEqual(list.stickyRows, [800])
        XCTAssertTrue(list.stickyFixed)
        XCTAssertTrue(rt.applyListOps("items", [.patch(key: .int(799), fields: ["bounce": .int(1)], at: 799)]))
        XCTAssertTrue(rt.applyListOps("items", [.patch(key: .int(800), fields: ["mode": .bool(true)], at: 800)]))
        _ = rt.flush()
        engine.layout(rt.root, in: CGSize(width: 320, height: 480))
        XCTAssertEqual(list.stickyRows, [800])
        XCTAssertFalse(list.stickyFixed)
        XCTAssertTrue(rt.applyListOps("items", [.patch(key: .int(800), fields: ["mode": .bool(false)], at: 800)]))
        _ = rt.flush()
        engine.layout(rt.root, in: CGSize(width: 320, height: 480))
        XCTAssertEqual(list.stickyRows ?? [], [])
        XCTAssertFalse(list.stickyFixed)
        XCTAssertTrue(rt.applyListOps("items", [.patch(key: .int(800), fields: ["mode": .string("fixed")], at: 800)]))
        _ = rt.flush()
        XCTAssertEqual(list.stickyRows, [800])
        XCTAssertTrue(list.stickyFixed)

        let section = try LoomCompiler.compile(source.replacingOccurrences(of: ".sticky(item.mode)", with: ".section(item.mode)"))
        let (sectionRT, _, sectionList) = try runtime(section, items: items)
        XCTAssertEqual(sectionList.sectionRows, [800])
        XCTAssertEqual(sectionList.stickyRows ?? [], [])
        XCTAssertTrue(sectionRT.applyListOps("items", [.patch(key: .int(799), fields: ["bounce": .int(9)], at: 799)]))
        XCTAssertTrue(sectionRT.applyListOps("items", [.patch(key: .int(800), fields: ["mode": .bool(false)], at: 800)]))
        _ = sectionRT.flush()
        XCTAssertEqual(sectionList.sectionRows ?? [], [])
        XCTAssertEqual(sectionList.stickyRows ?? [], [])
    }

    func testNeighbourHeadersAfterUnrelatedAndPrecedingFieldEdits() throws {
        let doc = try LoomCompiler.compile("""
        state items = []
        ScrollView { List { for item, i in items key item.id {
            if i == 0 || item.day != items[i - 1].day { Text(item.day).sticky() }
            Rect().frame(height: 30)
        } } }
        """)
        var items = (0..<1000).map { record($0, "d\($0 / 10)") }
        let (rt, engine, list) = try runtime(doc, items: items)
        let expected = Array(stride(from: 0, to: 1000, by: 10))
        XCTAssertEqual(list.stickyRows, expected)
        let before = rt.stats.evaluations
        XCTAssertTrue(rt.applyListOps("items", [
            .patch(key: .int(749), fields: ["bounce": .int(1)], at: 749),
            .patch(key: .int(750), fields: ["progress": .int(5)], at: 750),
        ]))
        _ = rt.flush()
        print("STICKY_NEIGHBOUR_UNRELATED_EVALS", rt.stats.evaluations - before)
        if ProcessInfo.processInfo.environment["LOOM_EXPECT_STICKY_FAST"] == "1" {
            XCTAssertLessThan(rt.stats.evaluations - before, 6)
        }
        XCTAssertEqual(list.stickyRows, expected)
        engine.layout(rt.root, in: CGSize(width: 320, height: 480))
        // Changing the prior row's day must alter row 750's header too.
        XCTAssertTrue(rt.applyListOps("items", [.patch(key: .int(749), fields: ["day": .string("d75")], at: 749)]))
        _ = rt.flush()
        engine.layout(rt.root, in: CGSize(width: 320, height: 480))
        XCTAssertEqual(list.stickyRows, expected.map { $0 == 750 ? 749 : $0 })
        guard case let .list(updated) = rt.value(of: "items") else { return XCTFail("missing items") }
        items = updated
        let (_, _, fresh) = try runtime(doc, items: items)
        XCTAssertEqual(list.stickyRows, fresh.stickyRows)
        XCTAssertEqual(list.sectionRows, fresh.sectionRows)
        // Full replacement must never be incorrectly treated as a disjoint patch.
        items[749] = record(749, "d74")
        rt.set("items", .list(items))
        _ = rt.flush()
        XCTAssertEqual(list.stickyRows, expected)
    }

    func testComplexHostPredicateMustReevaluateUnrelatedPatch() throws {
        final class Environment: LoomEnvironment {
            var header = true
            var calls = 0
            func localized(_ key: String) -> String {
                calls += 1
                return header ? "yes" : "no"
            }
        }
        let doc = try LoomCompiler.compile("""
        state items = []
        ScrollView { List { for item in items key item.id {
            if l10n(item.day) == "yes" { Text("header").sticky() }
            Rect().frame(height: 30)
        } } }
        """)
        let env = Environment()
        let items = (0..<80).map { record($0, "d\($0)") }
        let (rt, _, list) = try runtime(doc, items: items, environment: env)
        XCTAssertEqual(list.stickyRows?.count, items.count)
        env.header = false
        env.calls = 0
        XCTAssertTrue(rt.applyListOps("items", [.patch(key: .int(79), fields: ["bounce": .int(4)], at: 79)]))
        _ = rt.flush()
        XCTAssertGreaterThan(env.calls, 0, "do not skip host calls")
        XCTAssertFalse(list.stickyRows?.contains(79) ?? true)
    }

    private func work(_ runtime: LoomRuntime) -> Int {
        Mirror(reflecting: runtime).children.first(where: { $0.label == "work" })?.value as? Int ?? -1
    }

    private func percentile(_ samples: [UInt64], _ q: Double) -> Double {
        let sorted = samples.sorted()
        let i = min(sorted.count - 1, max(0, Int((Double(sorted.count) * q).rounded(.up)) - 1))
        return Double(sorted[i]) / 1e6
    }

    private func geometryChecksum(_ list: Element) -> UInt64 {
        var hash: UInt64 = 1469598103934665603
        for value in list.rowOffsets + list.rowHeightList {
            hash = (hash ^ Double(value).bitPattern) &* 1099511628211
        }
        for row in list.children {
            for value in [row.frame.minX, row.frame.minY, row.frame.width, row.frame.height] {
                hash = (hash ^ Double(value).bitPattern) &* 1099511628211
            }
        }
        for section in list.sectionRows ?? [] { hash = (hash ^ UInt64(section)) &* 1099511628211 }
        return hash
    }

    func testOfficialEmojiPickerStickyPatchTiming() throws {
        let doc = try officialDocument("emoji-picker-fling")
        var seed = SeededData(seed: 41)
        let items = seed.emojiItems(4500, section: 110, animated: 0.35)
        let expected = items.indices.filter { field(items[$0], "header").isTruthy }
        let viewport = CGSize(width: 520, height: 1360)
        let samples = ProcessInfo.processInfo.environment["LOOM_STICKY_SAMPLES"].flatMap(Int.init) ?? 12
        for sample in 0..<samples {
            let session = LoomLayoutSession(document: doc, state: ["items": .list(items)], measurer: Measurer(), trust: .app, visibleRowsOnly: true)
            let rt = session.runtime
            _ = session.layout(in: viewport)
            let list = try XCTUnwrap(rt.lazyForEaches.first)
            XCTAssertEqual(list.stickyRows, expected)
            let before = rt.stats.evaluations
            let startWork = work(rt)
            var timings: [UInt64] = [], pure: [UInt64] = [], mixed: [UInt64] = [], recent: [UInt64] = []
            for frame in 0..<240 {
                let updatesRecent = frame % 8 == 0
                let updatesItems = frame % 6 == 0
                let start = DispatchTime.now().uptimeNanoseconds
                if updatesRecent { rt.set("recent", .int(frame / 8 % 28)) }
                if updatesItems {
                    let ops = (0..<4).map { LoomListOp.patch(key: .int(frame + $0 + 1), fields: ["bounce": .int(frame + 1)], at: frame + $0 + 1) }
                    XCTAssertTrue(rt.applyListOps("items", ops))
                }
                _ = rt.flush()
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                if updatesRecent || updatesItems { timings.append(elapsed) }
                if updatesRecent && updatesItems { mixed.append(elapsed) }
                else if updatesItems { pure.append(elapsed) }
                else if updatesRecent { recent.append(elapsed) }
                _ = session.layout(in: viewport)
            }
            XCTAssertEqual(list.stickyRows, expected)
            print("STICKY_EMOJI_SAMPLE \(sample) ms=\(Double(timings.reduce(0,+))/1e6) p50=\(percentile(timings,0.5)) p95=\(percentile(timings,0.95)) pureP50=\(percentile(pure,0.5)) pureP95=\(percentile(pure,0.95)) mixedP95=\(percentile(mixed,0.95)) recentP95=\(percentile(recent,0.95)) evaluations=\(rt.stats.evaluations-before) steps=\(work(rt)-startWork) geometry=\(geometryChecksum(list)) rows=\(list.children.count)")
        }
    }

    func testOfficialChatFlingStickyPatchTiming() throws {
        let doc = try officialDocument("chat-fling-live")
        var seed = SeededData(seed: 1)
        let items = seed.messages(10_000)
        let viewport = CGSize(width: 960, height: 1360)
        var count = items.count
        var events: [[LoomListOp]] = Array(repeating: [], count: 240)
        for frame in 0..<240 {
            if frame % 12 == 6 {
                events[frame].append(.insert(at: count, record: seed.message(count + 1)))
                count += 1
            }
            if frame % 3 == 0 {
                let index = seed.random.int(9900..<10_000)
                let reactions = (0..<seed.random.int(1..<6)).map { seed.reaction($0) }
                events[frame].append(.patch(key: .int(index + 1), fields: ["reactions": .list(reactions)], at: index))
            }
        }
        let samples = ProcessInfo.processInfo.environment["LOOM_STICKY_SAMPLES"].flatMap(Int.init) ?? 12
        for sample in 0..<samples {
            let session = LoomLayoutSession(document: doc, state: ["messages": .list(items)], measurer: Measurer(), trust: .app, visibleRowsOnly: true)
            let rt = session.runtime
            _ = session.layout(in: viewport)
            let list = try XCTUnwrap(rt.lazyForEaches.first)
            let before = rt.stats.evaluations
            let startWork = work(rt)
            var timings: [UInt64] = [], pure: [UInt64] = [], mixed: [UInt64] = []
            let diagnostic = ProcessInfo.processInfo.environment["LOOM_STICKY_MIXED_WORK"] == "1"
            var mixedEvaluations = 0, mixedSteps = 0, mixedFrames = 0
            for ops in events {
                let structural = diagnostic && ops.contains(where: \.changesStructure)
                let startEvaluations = structural ? rt.stats.evaluations : 0
                let startSteps = structural ? work(rt) : 0
                let start = DispatchTime.now().uptimeNanoseconds
                for op in ops {
                    rt.animateNextFlush(0.25)
                    _ = rt.applyListOps("messages", [op])
                }
                _ = rt.flush()
                let elapsed = DispatchTime.now().uptimeNanoseconds - start
                if structural {
                    mixedEvaluations += rt.stats.evaluations - startEvaluations
                    mixedSteps += work(rt) - startSteps
                    mixedFrames += 1
                }
                if !ops.isEmpty {
                    timings.append(elapsed)
                    if ops.contains(where: \.changesStructure) { mixed.append(elapsed) }
                    else { pure.append(elapsed) }
                }
                _ = session.layout(in: viewport)
            }
            guard case let .list(updated) = rt.value(of: "messages") else { return XCTFail("missing messages") }
            let expected = updated.indices.filter { i in
                i == 0 || !VM.equal(field(updated[i], "day"), field(updated[i - 1], "day"))
            }
            XCTAssertEqual(list.stickyRows, expected)
            if diagnostic {
                XCTAssertEqual(mixedFrames, 20)
                print("STICKY_CHAT_MIXED_WORK \(sample) frames=\(mixedFrames) evaluations=\(mixedEvaluations) steps=\(mixedSteps) batchSize=\(MemoryLayout<PendingListOpBatch>.size) batchStride=\(MemoryLayout<PendingListOpBatch>.stride)")
            }
            print("STICKY_CHAT_SAMPLE \(sample) ms=\(Double(timings.reduce(0,+))/1e6) p50=\(percentile(timings,0.5)) p95=\(percentile(timings,0.95)) pureP50=\(percentile(pure,0.5)) pureP95=\(percentile(pure,0.95)) mixedP95=\(percentile(mixed,0.95)) evaluations=\(rt.stats.evaluations-before) steps=\(work(rt)-startWork) geometry=\(geometryChecksum(list)) rows=\(list.children.count)")
        }
    }
}
