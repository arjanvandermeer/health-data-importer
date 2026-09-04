public enum ProcessingDataCopyPolicy {
    public static func copyableContent(
        _ content: String,
        isAvailable: Bool
    ) -> String? {
        guard isAvailable, !content.isEmpty else {
            return nil
        }
        return content
    }
}
