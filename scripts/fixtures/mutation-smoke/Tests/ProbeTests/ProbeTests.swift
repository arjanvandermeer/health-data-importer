import Testing
@testable import Probe
@Test func boundaries() { #expect(!positive(0)); #expect(positive(1)); #expect(!positive(-1)) }
@Test func nestedBranches() { #expect(nested(3) == 3) }
