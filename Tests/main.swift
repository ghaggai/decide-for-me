import Foundation

func check(_ ok: Bool, _ name: String) {
    if !ok { print("FAIL: \(name)"); exit(1) }
    print("ok: \(name)")
}

let hex = String(repeating: "ab", count: 64)
let plain = Data(#"[{"stage":"request","round":7},{"data":{"randomness":"\#(hex)","round":7}}]"#.utf8)
check(Decider.parse(plain) == Pulse(value: hex, round: 7), "parses a string value")

let dag = Data(#"{"payload":{"randomness":{"/":{"bytes":"\#(hex)"}}}}"#.utf8)
check(Decider.parse(dag)?.value == hex, "parses a DAG-JSON value")
check(Decider.parse(Data("<html>".utf8)) == nil, "rejects non-JSON")
check(Decider.normalize(" Skip   Breakfast? ") == "skip breakfast", "normalizes questions")

let yes = (0..<10_000).filter { _ in
    Decider.answer(beacon: hex, salt: Decider.newSalt(), question: "q")
}.count
check(yes > 4_700 && yes < 5_300, "close to 50/50 (\(yes) of 10000)")
