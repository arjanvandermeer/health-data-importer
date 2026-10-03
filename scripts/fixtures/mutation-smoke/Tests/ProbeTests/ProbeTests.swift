import Testing
@testable import Probe
@Test func boundaries() { #expect(!positive(0)); #expect(positive(1)); #expect(!positive(-1)) }
@Test func nestedBranches() { #expect(nested(3) == 3) }
@Test func ternaryBranches() { #expect(ordered(1, 2, true)); #expect(!ordered(1, 1, true)); #expect(ordered(2, 1, false)); #expect(!ordered(1, 1, false)) }
