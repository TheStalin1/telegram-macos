import Foundation

private struct InvalidSharedSource: Error {}

func generate() throws {
    let arguments = CommandLine.arguments
    guard arguments.count == 4 else { throw InvalidSharedSource() }
    let alias = URL(fileURLWithPath: arguments[1])
    let input = URL(fileURLWithPath: arguments[2])
    let output = URL(fileURLWithPath: arguments[3])
    let name = input.lastPathComponent
    let expected = "../TelegramTheme/" + name
    let files = FileManager.default
    guard alias.lastPathComponent == name, output.lastPathComponent == name,
          try files.attributesOfItem(atPath: arguments[2])[.type] as? FileAttributeType == .typeRegular else {
        throw InvalidSharedSource()
    }
    if let destination = try? files.destinationOfSymbolicLink(atPath: arguments[1]) {
        guard destination.replacingOccurrences(of: "\\", with: "/") == expected else { throw InvalidSharedSource() }
    } else {
        guard try files.attributesOfItem(atPath: arguments[1])[.type] as? FileAttributeType == .typeRegular,
              try Data(contentsOf: alias) == Data(expected.utf8) else { throw InvalidSharedSource() }
    }
    let data = try Data(contentsOf: input)
    if (try? Data(contentsOf: output)) != data {
        try data.write(to: output, options: .atomic)
    }
}

do {
    try generate()
} catch {
    FileHandle.standardError.write(Data("GenerateThemeShareSource: \(error)\n".utf8))
    exit(1)
}
