import Foundation

/// Parsers for the sizes and ages people type on a command line ("20GB", "500m", "30d").
public enum UnitSpec {
    /// "20GB", "1.5 TB", "500m", "2GiB". GB/MB/TB are decimal, like Finder; the "i" forms are binary.
    public static func bytes(_ text: String) -> Int64? {
        let s = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return nil }
        let table: [(String, Double)] = [
            ("tib", pow(1024, 4)), ("gib", pow(1024, 3)), ("mib", pow(1024, 2)), ("kib", 1024),
            ("tb", pow(1000, 4)), ("gb", pow(1000, 3)), ("mb", pow(1000, 2)), ("kb", 1000),
            ("t", pow(1000, 4)), ("g", pow(1000, 3)), ("m", pow(1000, 2)), ("k", 1000), ("b", 1),
        ]
        for (suffix, factor) in table where s.hasSuffix(suffix) {
            let number = s.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            guard let n = Double(number), n >= 0, n.isFinite else { return nil }
            return Int64(n * factor)
        }
        return Double(s).flatMap { $0 >= 0 && $0.isFinite ? Int64($0) : nil }
    }

    /// "30d", "30", "2w", "3m" (months of 30 days) → days.
    public static func days(_ text: String) -> Int? {
        let s = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard let last = s.last else { return nil }
        let factor: Int
        let digits: String
        switch last {
        case "d": factor = 1; digits = String(s.dropLast())
        case "w": factor = 7; digits = String(s.dropLast())
        case "m": factor = 30; digits = String(s.dropLast())
        default: factor = 1; digits = s
        }
        guard let n = Int(digits), n >= 0 else { return nil }
        return n * factor
    }
}
