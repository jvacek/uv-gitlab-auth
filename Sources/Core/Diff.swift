public struct DiffLine: Equatable, Sendable {
    public enum Kind: Sendable { case same, removed, added }
    public let kind: Kind
    public let text: String

    public init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }
}

public enum Diff {
    /// A line diff in the order a unified diff shows it: removals before the additions that replace them.
    public static func lines(_ before: String, _ after: String) -> [DiffLine] {
        let old = split(before)
        let new = split(after)
        let difference = new.difference(from: old)
        let removed = Set(difference.removals.map(offset))
        let inserted = Set(difference.insertions.map(offset))

        var result: [DiffLine] = []
        var (i, j) = (0, 0)
        while i < old.count || j < new.count {
            if i < old.count, removed.contains(i) {
                result.append(DiffLine(.removed, old[i]))
                i += 1
            } else if j < new.count, inserted.contains(j) {
                result.append(DiffLine(.added, new[j]))
                j += 1
            } else {
                result.append(DiffLine(.same, old[i]))
                i += 1
                j += 1
            }
        }
        return result
    }

    private static func offset(_ change: CollectionDifference<String>.Change) -> Int {
        switch change {
        case .insert(let offset, _, _), .remove(let offset, _, _): offset
        }
    }

    private static func split(_ text: String) -> [String] {
        text.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
    }
}
