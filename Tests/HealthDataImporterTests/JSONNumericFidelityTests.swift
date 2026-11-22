import Foundation
import Testing
@testable import HealthDataImporterCore

@Test func jsonNumbersZeroAndOneAreNotBooleans() throws {
    let source = #"{"zero":0,"one":1,"true":true,"false":false,"decimal":0.1,"negative":-1}"#
    let parsed = try HealthKitResponseParser().parse(source)
    #expect(parsed.root["zero"] == .number(0))
    #expect(parsed.root["one"] == .number(1))
    #expect(parsed.root["true"] == .bool(true))
    #expect(parsed.root["false"] == .bool(false))
    #expect(parsed.root["decimal"] == .number(0.1))
    #expect(parsed.root["negative"] == .number(-1))
    let encoded = try parsed.serialized()
    #expect(try HealthKitResponseParser().parse(encoded).root == parsed.root)
    #expect(try JSONValue(any: true) == .bool(true))
    #expect(try JSONValue(any: false) == .bool(false))
    #expect(try JSONValue(any: 0) == .number(0))
    #expect(try JSONValue(any: 1) == .number(1))
}
