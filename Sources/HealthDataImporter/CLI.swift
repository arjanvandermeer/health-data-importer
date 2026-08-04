import Foundation
import HealthDataImporterCLIKit

@main
struct HealthDataImporterCLI {
    static func main() async {
        let status = await CLIApplication.live.run(arguments: CommandLine.arguments)
        if status != 0 {
            Foundation.exit(Int32(status))
        }
    }
}
