import Foundation
import XCTest
@testable import LoomCore
@testable import LoomCompiler

final class LocalVoiceFastRecordTests: XCTestCase {
    private final class Measurer: TextMeasurer {
        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize {
            let natural = CGFloat(element.style.text.count * 7)
            let width = min(maxWidth, natural)
            return CGSize(width: width, height: 16 * max(1, (natural / max(1, width)).rounded(.up)))
        }
        func imageSize(_ element: Element) -> CGSize { CGSize(width: 30, height: 40) }
    }

    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private func scene(_ name: String) throws -> Document {
        let path = env["LOOM_SCENE_PATH"] ??
            "/workspace/scratch/20ec6f2df357/telegram-contest/Loom/Benchmarks/LoomLayoutBench/Scenes/Scenarios"
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let file = folder.appendingPathComponent(name + ".loom")
        return try LoomCompiler.compile(String(contentsOf: file, encoding: .utf8), modules: { path, _ in
            let module = folder.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
            return LoomModuleSource(id: module.path, text: try String(contentsOf: module, encoding: .utf8))
        }, sourceID: file.path)
    }

    private func word(_ word: UInt64, _ hash: inout UInt64) { hash = (hash ^ word) &* 1099511628211 }
    private func textHash(_ text: String, _ hash: inout UInt64) {
        word(UInt64(text.utf8.count), &hash)
        for b in text.utf8 { word(UInt64(b), &hash) }
    }
    private func valueHash(_ value: Value, _ hash: inout UInt64) {
        switch value {
        case .null: word(0, &hash)
        case let .bool(b): word(b ? 1 : 2, &hash)
        case let .int(n): word(3, &hash); word(UInt64(bitPattern: Int64(n)), &hash)
        case let .double(n): word(4, &hash); word(n.bitPattern, &hash)
        case let .string(s): word(5, &hash); textHash(s, &hash)
        case let .list(values):
            word(6, &hash); word(UInt64(values.count), &hash)
            for x in values { valueHash(x, &hash) }
        case let .record(record):
            word(7, &hash); word(UInt64(record.count), &hash)
            for (k,v) in record { textHash(k, &hash); valueHash(v, &hash) }
        case let .spans(parsed):
            word(8, &hash); textHash(parsed.string, &hash)
            for run in parsed.rich.runs {
                word(UInt64(run.location), &hash); word(UInt64(run.length), &hash)
                textHash(run.weight ?? "", &hash); textHash(run.link ?? "", &hash)
            }
        }
    }

    private func snapshot(_ root: Element) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        var scopes: [ObjectIdentifier: Int] = [:]
        func walk(_ e: Element) {
            word(UInt64(e.kind.rawValue), &hash)
            word(UInt64(UInt32(bitPattern: e.node)), &hash)
            valueHash(e.key, &hash)
            let scopeID = ObjectIdentifier(e.scope)
            if let previous = scopes[scopeID] { word(UInt64(previous), &hash) }
            else {
                let new = scopes.count
                scopes[scopeID] = new
                word(UInt64(new), &hash)
                word(UInt64(e.locals.count), &hash)
                for value in e.locals { valueHash(value, &hash) }
            }
            for x in [e.frame.minX, e.frame.minY, e.frame.width, e.frame.height, e.scrollOffset.y] {
                word(Double(x).bitPattern, &hash)
            }
            word(UInt64(e.values.count), &hash)
            for value in e.values { valueHash(value, &hash) }
            textHash(e.style.text, &hash); textHash(e.style.image, &hash)
            textHash(e.style.background?.string ?? "", &hash); textHash(e.style.foreground?.string ?? "", &hash)
            word(e.style.hidden ? 1 : 0, &hash)
            word(UInt64(e.dirty.rawValue), &hash)
            for s in e.deps.slots { word(UInt64(s), &hash) }
            word(0xffff, &hash)
            for s in e.subtreeDeps.slots { word(UInt64(s), &hash) }
            word(0xffff, &hash)
            for k in e.selectorKeys { word(UInt64(k.slot), &hash); valueHash(k.key, &hash) }
            word(UInt64(e.children.count), &hash)
            for child in e.children { walk(child) }
        }
        walk(root)
        return hash
    }

    private func percentile(_ t: [UInt64], _ p: Double) -> Double {
        let sorted = t.sorted()
        return Double(sorted[max(0, min(sorted.count - 1, Int(ceil(Double(sorted.count) * p)) - 1))])/1e6
    }

    private func voiceState(_ seed: inout SeededData) -> [String: Value] {
        ["messages": .list(seed.messages(500, kinds: ["voice","voice","text","file"])),
         "speakers": .list(seed.speakers(8))]
    }

    private func speakerValues(_ frame: Int) -> Value {
        .list((0..<8).map { index in
            .record(["id": .int(index), "name": .string(SeededData.names[index]), "hue": .int(index * 45),
                     "level": .double(abs(sin(Double(frame + index * 9) / 11)))])
        })
    }

    private func voicePatches(_ frame: Int) -> [LoomListOp] {
        let progress = (Double(frame) / 240).truncatingRemainder(dividingBy: 1)
        return (0..<6).map { index in
            .patch(key: .int(500 - index * 2), fields: ["progress": .double(progress), "playing": .bool(true)], at: 499 - index * 2)
        }
    }

    func testVoicePlaybackSeededPortableLayout() throws {
        let doc = try scene("voice-playback")
        let size = CGSize(width: 960, height: 1360)
        let frames = env["LOOM_PRUNE_FRAMES"].flatMap(Int.init) ?? 240
        let proofs = env["LOOM_PRUNE_PROOF"] == "1"
        let samples = env["LOOM_PRUNE_SAMPLES"].flatMap(Int.init) ?? 12
        let enabled = LoomRuntime.fastRecordScreenEnabled
        let counting = LoomRuntime.fastRecordScreenCounting
        XCTAssertEqual(enabled, env["LOOM_FAST_RECORD_ENABLED"] == "1")
        XCTAssertEqual(counting, env["LOOM_FAST_RECORD_COUNTING"] == "1")
        XCTAssertEqual(proofs, counting)
        print("PRUNE_FLAGS enabled=\(enabled ? 1 : 0) counting=\(counting ? 1 : 0) frames=\(frames)")
        var seed = SeededData(seed: 9)
        let initial = voiceState(&seed)
        let records = try XCTUnwrap(initial["messages"]?.asList)
        XCTAssertEqual(records.map { VM.field($0, "id") }, (1...500).map(Value.int))
        let patchKeys = Set((0..<6).map { Value.int(500 - $0 * 2) })
        let schedule = (0..<frames).map { frame in (frame % 4 == 0 ? speakerValues(frame) : nil, voicePatches(frame)) }
        for sample in (proofs ? 0 : -1)..<(proofs ? 1 : samples) {
            let session = LoomLayoutSession(document: doc, state: initial, measurer: Measurer(), trust: .app, visibleRowsOnly: true)
            _ = session.layout(in: size)
            let runtime = session.runtime
            let rows = try XCTUnwrap(runtime.lazyForEaches.first { $0.rowCount == 500 })
            var thread: Element?
            runtime.root.forEachDescendant { e in if e.kind == .scroll && e.style.id == "thread" { thread = e } }
            let scroll = try XCTUnwrap(thread)
            XCTAssertTrue(scroll.anchorsBottom)
            XCTAssertGreaterThan(scroll.maxScrollOffset, 0)
            let startVisits = runtime.fastRecordScreenVisits
            let startChecks = runtime.fastRecordScreenChecks
            let startSkips = runtime.fastRecordScreenHits
            let startEvals = runtime.stats.evaluations
            let startRows = runtime.stats.rowUpdates
            let startMeasures = session.engine.measureCount
            let startElements = runtime.stats.elements
            var checksums: [UInt64] = []
            var times: [UInt64] = []
            var affectedTimes: [UInt64] = []
            var affectedFrames: [Int] = []
            var actualPatchedRealizedRows = 0
            var scrollActions = 0
            var speakerActions = 0
            for frame in 0..<frames {
                let active = rows.children.filter { patchKeys.contains($0.key) }.count
                actualPatchedRealizedRows += active
                let step = frame % 90
                let wheel = step < 10
                let moved = CGFloat(Int32(60 * min(1, Double(step + 1) / 4)))
                let (speakers, patches) = schedule[frame]
                let begin = DispatchTime.now().uptimeNanoseconds
                if let speakers { runtime.set("speakers", speakers) }
                let applied = runtime.applyListOps("messages", patches)
                if wheel {
                    scroll.sticksToBottom = false
                    scroll.scrollOffset.y = max(0, min(scroll.maxScrollOffset, scroll.scrollOffset.y - moved))
                }
                let root = session.layout(in: size)
                let elapsed = DispatchTime.now().uptimeNanoseconds - begin
                times.append(elapsed)
                if active > 0 { affectedTimes.append(elapsed); affectedFrames.append(frame) }
                if wheel { scrollActions += 1 }
                if speakers != nil { speakerActions += 1 }
                if proofs {
                    XCTAssertTrue(applied)
                    let current = try XCTUnwrap(runtime.value(of: "messages")?.asList)
                    XCTAssertEqual(current.count, 500)
                    let progress = (Double(frame) / 240).truncatingRemainder(dividingBy: 1)
                    for index in 0..<6 {
                        let row = current[499 - index * 2]
                        XCTAssertEqual(VM.field(row, "playing"), .bool(true))
                        XCTAssertEqual(VM.field(row, "progress"), .double(progress))
                    }
                    if let speakers { XCTAssertEqual(runtime.value(of: "speakers"), speakers) }
                    checksums.append(snapshot(root))
                }
            }
            let visits = runtime.fastRecordScreenVisits - startVisits
            let checks = runtime.fastRecordScreenChecks - startChecks
            let skips = runtime.fastRecordScreenHits - startSkips
            let checksum = snapshot(runtime.root)
            XCTAssertGreaterThan(actualPatchedRealizedRows, 0, "headless workload must actually patch realized rows")
            XCTAssertGreaterThan(affectedTimes.count, 0)
            XCTAssertEqual(speakerActions, (frames + 3)/4)
            XCTAssertEqual(rows.rowCount, 500)
            if proofs {
                XCTAssertEqual(checksums.count, frames)
                XCTAssertGreaterThan(visits, 0)
                XCTAssertGreaterThan(checks, 0, "real forwarded-record patch matching must execute")
                if enabled {
                    XCTAssertGreaterThan(skips, 0, "candidate must actually bypass generic record read-flow matching")
                    XCTAssertLessThanOrEqual(skips, checks)
                } else {
                    XCTAssertEqual(skips, 0)
                }
                print("PRUNE_PROOFS \(checksums)")
                print("PRUNE_VISITS visits=\(visits) checks=\(checks) skips=\(skips)")
            }
            if sample >= 0 {
                print("PRUNE_SAMPLE \(sample) count=\(times.count) ms=\(Double(times.reduce(0,+))/1e6) p50=\(percentile(times,0.5)) p95=\(percentile(times,0.95)) activeFrames=\(affectedTimes.count) activeSum=\(Double(affectedTimes.reduce(0,+))/1e6) activeP95=\(percentile(affectedTimes,0.95)) patchedRows=\(actualPatchedRealizedRows) speakerActions=\(speakerActions) scrollActions=\(scrollActions) checksum=\(checksum) measures=\(session.engine.measureCount-startMeasures) evals=\(runtime.stats.evaluations-startEvals) rowUpdates=\(runtime.stats.rowUpdates-startRows) elements=\(runtime.stats.elements-startElements)")
                print("PRUNE_TIMES \(sample) \(times)")
                print("PRUNE_ACTIVE_FRAMES \(sample) \(affectedFrames)")
            }
        }
    }

    func testNestedScopeSelectorAndActionSafety() throws {
        let doc = try LoomCompiler.compile("""
        component Details(item) {
            HStack { Text(item.title).id("nested-title"); Text(item.note) }
        }
        state rows = []
        state selected = 0
        state observed = 0
        ScrollView {
            List {
                for r in rows key r.id {
                    VStack {
                        HStack { Text(r.title).id("title"); Text(r.note) }
                        HStack { Text(r.title).hidden(selected == r.id).id("selector"); Text(r.note) }
                        if r.show { HStack { Text("shown").id("branch"); Text(r.note) } }
                        else { HStack { Text("hidden").id("branch"); Text(r.note) } }
                        Details(item: r)
                        HStack { Text("tap").id("tap").onTap { observed = r.progress }; Text(r.note) }
                    }
                }
            }
        }
        """)
        let record: Value = .record(["id": .int(1), "title": .string("original"), "note": .string("note"), "progress": .int(0), "show": .bool(true)])
        for trust in [LoomTrust.app, .untrusted] {
            let session = LoomLayoutSession(document: doc, state: ["rows": .list([record])], measurer: Measurer(), trust: trust, visibleRowsOnly: true)
            let runtime = session.runtime
            _ = session.layout(in: CGSize(width: 320,height: 480))
            func find(_ id: String) throws -> Element {
                var elements: [Element] = []
                runtime.root.forEachDescendant { if $0.style.id == id { elements.append($0) } }
                XCTAssertEqual(elements.count,1)
                return try XCTUnwrap(elements.first)
            }
            let title = try find("title")
            let nested = try find("nested-title")
            let selector = try find("selector")
            let branch = try find("branch")
            let tap = try find("tap")
            func patch(_ fields: [String: Value]) {
                XCTAssertTrue(runtime.applyListOps("rows", [.patch(key: .int(1), fields: fields, at: 0)]))
                _ = session.layout(in: CGSize(width: 320,height: 480))
            }
            patch(["progress": .int(42)])
            XCTAssertTrue(try find("title") === title)
            XCTAssertTrue(try find("nested-title") === nested)
            XCTAssertTrue(try find("branch") === branch)
            XCTAssertTrue(try find("tap") === tap)
            let action = try XCTUnwrap(tap.style.onTap)
            runtime.perform(action: action, on: tap)
            XCTAssertEqual(runtime.value(of: "observed"), .int(42))
            runtime.set("selected", .int(1))
            patch(["progress": .int(43), "title": .string("changed")])
            XCTAssertTrue(selector.style.hidden)
            XCTAssertEqual(title.style.text, "changed")
            XCTAssertEqual(nested.style.text, "changed")
            patch(["show": .bool(false)])
            XCTAssertFalse(try find("branch") === branch)
            XCTAssertEqual(try find("branch").style.text, "hidden")
            patch(["show": .bool(true)])
            XCTAssertEqual(try find("branch").style.text, "shown")
            runtime.set("selected", .int(0))
            _ = session.layout(in: CGSize(width: 320,height: 480))
            XCTAssertFalse(selector.style.hidden)
            runtime.perform(action: action, on: tap)
            XCTAssertEqual(runtime.value(of: "observed"), .int(43))
            print("PRUNE_REGRESSION trust=\(trust) checksum=\(snapshot(runtime.root))")
        }
    }
}
