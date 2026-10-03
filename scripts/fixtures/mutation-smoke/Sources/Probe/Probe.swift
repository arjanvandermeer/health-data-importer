public func positive(_ value: Int) -> Bool { value > 0 }
public func uncovered(_ value: Int) -> Bool { value < 0 }
public func nested(_ value: Int) -> Int { var values: [Int] = []; if value > 0 { for item in 0..<value { values.append(item) } }; return values.count }
public func ordered(_ a: Int, _ b: Int, _ ascending: Bool) -> Bool { ascending ? a < b : a > b }
