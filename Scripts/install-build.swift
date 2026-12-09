import Foundation

// Source and destination live on the same volume under dist.
let manager = FileManager.default
let source = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
if manager.fileExists(atPath: destination.path) {
    _ = try manager.replaceItemAt(destination, withItemAt: source, options: .usingNewMetadataOnly)
} else {
    try manager.moveItem(at: source, to: destination)
}
