import Foundation
import PackagePlugin

@main
struct ThemeShareSourcesPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        guard let module = target as? SourceModuleTarget else { throw InvalidSharedSources() }
        let discovered = Set(try FileManager.default.contentsOfDirectory(atPath: target.directory.string)
            .filter { $0.hasSuffix(".swift") })
        let compiled = Set(module.sourceFiles.map { fileName($0.path.string) })
        let names = discovered.subtracting(compiled).subtracting(["ResourcesQueue.swift"]).sorted()
        guard !names.isEmpty, Set(names.map { $0.lowercased() }).count == names.count,
              names.allSatisfy({ name in
                  !name.dropLast(6).isEmpty
                      && name.dropLast(6).utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
              }) else {
            throw InvalidSharedSources()
        }
        let tool = try context.tool(named: "GenerateThemeShareSource").path
        let canonical = joining(context.package.directory, "Sources", "TelegramTheme")
        return names.map { name in
            let alias = joining(target.directory, name)
            let input = joining(canonical, name)
            let output = joining(context.pluginWorkDirectory, name)
            return .buildCommand(
                displayName: "Generating Share source \(name)",
                executable: tool,
                arguments: [alias.string, input.string, output.string],
                inputFiles: [alias, input, tool],
                outputFiles: [output])
        }
    }

    private func fileName(_ path: String) -> String {
        return path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
    }

    private func joining(_ base: Path, _ parts: String...) -> Path {
        #if os(Windows)
        let separator = "\\"
        #else
        let separator = "/"
        #endif
        var result = base.string
        for part in parts {
            if !result.hasSuffix("/") && !result.hasSuffix("\\") { result += separator }
            result += part
        }
        return Path(result)
    }

    private struct InvalidSharedSources: Error {}
}
