// 版本比较不依赖区域设置和操作系统。段数和数值都有上限，防止输入异常
// 或整数溢出。尾零统一折叠，使 1.2 和 1.2.0 满足同一最低版本要求。
public struct ReleaseNumber:Comparable {
    private let segments:[Int]
    public init?(_ raw:String) {
        guard (1...59).contains(raw.utf8.count) else { return nil }
        let values = raw.split(separator:".",omittingEmptySubsequences:false)
        guard values.count <= 6 else { return nil }
        var parts = [Int]()
        for value in values {
            guard (1...9).contains(value.utf8.count), value.utf8.allSatisfy({ (48...57).contains($0) }),
                  let n = Int(value) else { return nil }
            parts.append(n)
        }
        while parts.last == 0 { parts.removeLast() }
        segments = parts
    }
    public static func < (lhs:Self,rhs:Self) -> Bool {
        lhs.segments.lexicographicallyPrecedes(rhs.segments)
    }
}
