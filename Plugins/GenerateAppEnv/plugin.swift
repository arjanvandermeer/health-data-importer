import PackagePlugin

@main
struct GenerateAppEnvPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let tool = try context.tool(named: "AppEnvGenerator")
        let output = context.pluginWorkDirectoryURL.appending(path: "GeneratedAppEnv.swift")
        let packageDirectory = context.package.directoryURL
        let rootEnv = packageDirectory.appending(path: ".env")
        let appEnv = packageDirectory.appending(path: "AppEnv.local")

        return [
            .buildCommand(
                displayName: "Generate app environment configuration",
                executable: tool.url,
                arguments: [
                    "--output", output.path,
                    "--env", rootEnv.path,
                    "--env", appEnv.path
                ],
                inputFiles: [],
                outputFiles: [output]
            )
        ]
    }
}
