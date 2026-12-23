import XCTest
@testable import LoomCore

final class FastRecordOperandEquivalenceTests: XCTestCase {
    func testEveryFastShapeMatchesGenericReadFlowAcrossPatchContexts() throws {
        let names = ["progress", "playing", "é", "e\u{301}"]
        let locals: [Int32] = [0, 1, 2, 65]
        var operands: [[Instr]] = [[.push(.int(3))], [.push(.null)], [.slot(0)], [.slot(0), .field("progress")]]
        for local in locals {
            operands.append([.local(local)])
            for key in names { operands.append([.local(local), .field(key)]) }
        }
        var exprs = operands.map(Expr.init(code:))
        let binaryOps: [BinaryOp] = [.add,.sub,.mul,.div,.mod,.eq,.ne,.lt,.le,.gt,.ge,.and,.or,.coalesce]
        for a in operands {
            for b in operands {
                for op in binaryOps { exprs.append(Expr(code: a + b + [.binary(op)])) }
            }
        }
        let fastCount = exprs.count
        exprs.append(Expr(code: [.local(1), .unary(.not)]))
        exprs.append(Expr(code: [.local(1), .field("progress"), .field("nested")]))
        exprs.append(Expr(code: [.local(1), .call(.str, 1)]))
        exprs.append(Expr(code: [.local(2), .local(1), .index]))
        let body = Int32(exprs.count)
        exprs.append(Expr(code: [.local(0), .field("progress")]))
        exprs.append(Expr(code: [.local(1), .each(.filter, body, 2)]))
        exprs.append(Expr(code: [.slot(0), .call(.str, 1)]))

        XCTAssertEqual(fastCount, operands.count + operands.count * operands.count * binaryOps.count)
        let doc = Document(state: [StateSlot(name: "selection", initial: .int(0))],
                           exprs: exprs, nodes: [Node(kind: .text)])
        let runtime = LoomRuntime(document: doc, trust: .app)

        func change(_ local: Int, _ fields: [String]) -> LocalRecordChange {
            LocalRecordChange(local: local, keys: fields, old: .record(["progress": .int(0)]))
        }
        let fieldSets: [[String]] = [[], ["progress"], ["playing"], ["é"], ["e\u{301}"], ["progress", "playing"], ["absent"]]
        var multiple = SlotSet(1)
        multiple.insert(65)
        let wholes: [SlotSet] = [.empty, SlotSet(0), SlotSet(1), SlotSet(2), SlotSet(65), multiple]
        let forwarded: [[LocalRecordChange]] = [
            [],
            [change(0, [])],
            [change(1, [])],
            [change(1, ["progress"])],
            [change(1, ["playing"])],
            [change(1, ["e\u{301}"])],
            [change(2, ["é"])],
            [change(65, ["progress"])],
            [change(0, ["playing"]), change(1, ["progress"])],
            [change(1, ["playing"]), change(1, ["progress"])],
            [change(1, []), change(2, ["playing"]), change(65, ["progress"])],
        ]
        let primary: [Int] = [-1, 0, 1, 2, 65, Int.max - 1]
        var contexts = 0, fastComparisons = 0, fallbackComparisons = 0
        for current in primary {
            for fields in fieldSets {
                for whole in wholes {
                    for records in forwarded {
                        let result = runtime.fastRecordScreenCompare(primary: current, fields: fields, whole: whole, records: records)
                        if let mismatch = result.mismatch {
                            XCTFail("fast/generic mismatch expression \(mismatch), primary \(current), fields \(fields), whole \(whole.slots), forwarded \(records.map { ($0.local, $0.keys) }) code \(exprs[mismatch].code)")
                            return
                        }
                        XCTAssertEqual(result.fast, fastCount + 1)
                        XCTAssertEqual(result.fallback, exprs.count - fastCount - 1)
                        if result.fast != fastCount + 1 || result.fallback != exprs.count - fastCount - 1 { return }
                        contexts += 1
                        fastComparisons += result.fast
                        fallbackComparisons += result.fallback
                    }
                }
            }
        }
        XCTAssertEqual(contexts, primary.count * fieldSets.count * wholes.count * forwarded.count)
        print("FAST_RECORD_EQUIVALENCE contexts=\(contexts) fast=\(fastComparisons) genericFallback=\(fallbackComparisons)")
    }
}
