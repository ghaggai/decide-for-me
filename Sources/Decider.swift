import Foundation
import CryptoKit

/// A value read from the CU Randomness Beacon (CURBy).
struct Pulse: Equatable {
    let value: String
    let round: Int?
}

enum Decider {
    static let beaconURLs = [
        "https://random.colorado.edu/api/curbyq/round/latest",
        "https://random.colorado.edu/api/chains/bafyriqhijw5soalbtppuwwjbskfiriqy6swa5qd5trgbzx4nypnu7mp7iyhx7m2iin2nxnglmngvjgirzb7bvlisxq3uygoik7ozbybxnftiw/pulses/latest"
    ]

    /// How long an answer stands before the same question can be asked again.
    static let lockSeconds: TimeInterval = 60 * 60

    /// Finds the first "randomness" field anywhere in the beacon's JSON.
    /// Accepts a plain string or the DAG-JSON form {"/": {"bytes": "..."}}.
    static func parse(_ data: Data) -> Pulse? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return search(json)
    }

    private static func search(_ node: Any) -> Pulse? {
        if let list = node as? [Any] {
            for item in list {
                if let found = search(item) { return found }
            }
        }
        if let dict = node as? [String: Any] {
            if let raw = dict["randomness"], let value = text(raw), value.count >= 32 {
                return Pulse(value: value, round: dict["round"] as? Int)
            }
            for child in dict.values {
                if let found = search(child) { return found }
            }
        }
        return nil
    }

    private static func text(_ raw: Any) -> String? {
        if let string = raw as? String { return string }
        let link = (raw as? [String: Any])?["/"] as? [String: Any]
        return link?["bytes"] as? String
    }

    /// A fair yes/no: one bit of a hash over the beacon value, local randomness and the question.
    /// The local salt means two clicks during the same beacon round are independent.
    static func answer(beacon: String?, salt: [UInt8], question: String) -> Bool {
        var input = Data((beacon ?? "").utf8)
        input.append(contentsOf: salt)
        input.append(Data(question.utf8))
        let digest = Array(SHA256.hash(data: input))
        return digest[0] & 1 == 1
    }

    static func newSalt() -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }

    /// "Skip breakfast? " and "skip   breakfast" count as the same question.
    static func normalize(_ question: String) -> String {
        question.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func fetchPulse() async -> Pulse? {
        for address in beaconURLs {
            guard let url = URL(string: address) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 4
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let pulse = parse(data) else { continue }
            return pulse
        }
        return nil
    }
}
