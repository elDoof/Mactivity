/// Dotted numeric version, tolerant of the leading "v" that release tags carry.
///
/// The updater's downgrade rejection rests entirely on this comparison, which
/// is why it lives where the tests can reach it.
public struct Version: Comparable, CustomStringConvertible {
    private let parts: [Int]

    public init?(_ string: String) {
        let trimmed = string.hasPrefix("v") ? String(string.dropFirst()) : string
        let fields = trimmed.split(separator: ".", omittingEmptySubsequences: false).map { field -> Int? in
            Int(field.prefix { $0.isNumber })
        }
        guard !fields.isEmpty, !fields.contains(where: { $0 == nil }) else { return nil }
        parts = fields.compactMap { $0 }
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    /// Missing trailing components count as zero, so "1.2" equals "1.2.0".
    public static func == (lhs: Version, rhs: Version) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }

    public static func < (lhs: Version, rhs: Version) -> Bool {
        for index in 0..<max(lhs.parts.count, rhs.parts.count) {
            let left = index < lhs.parts.count ? lhs.parts[index] : 0
            let right = index < rhs.parts.count ? rhs.parts[index] : 0
            if left != right { return left < right }
        }
        return false
    }
}
