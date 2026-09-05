import Foundation

enum AppleFoundationInputBudget {
    static let contextSize = 4_096
    static let fallbackSchemaTokenAllowance = 640
    static let fallbackFixedRequestTokenAllowance = 1_408
    static let reservedResponseTokens = 1_536
    static let safetyMarginTokens = 128
}
