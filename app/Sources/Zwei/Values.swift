import Foundation

extension Dictionary where Key == String, Value == Any {
    func str(_ k: String) -> String { self[k] as? String ?? "" }
    func num(_ k: String, _ d: Double = 0) -> Double { (self[k] as? NSNumber)?.doubleValue ?? d }
    func int(_ k: String, _ d: Int = 0) -> Int { (self[k] as? NSNumber)?.intValue ?? d }
    func bool(_ k: String, _ d: Bool = false) -> Bool { (self[k] as? NSNumber)?.boolValue ?? d }
    func list(_ k: String) -> [[String: Any]] { self[k] as? [[String: Any]] ?? [] }
    func dict(_ k: String) -> [String: Any] { self[k] as? [String: Any] ?? [:] }
}

extension String {
    func ifEmpty(_ s: String) -> String { isEmpty ? s : self }
}
