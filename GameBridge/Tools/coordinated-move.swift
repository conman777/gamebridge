import Foundation

guard CommandLine.arguments.count == 3 else { fatalError("source and destination required") }
let source = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
let manager = FileManager.default
guard manager.fileExists(atPath: source.path), !manager.fileExists(atPath: destination.path) else {
    fatalError("source must exist and destination must be absent")
}
var coordinationError: NSError?
var operationError: Error?
let coordinator = NSFileCoordinator(filePresenter: nil)
coordinator.coordinate(writingItemAt: source, options: .forMoving,
                       writingItemAt: destination, options: .forReplacing,
                       error: &coordinationError) { coordinatedSource, coordinatedDestination in
    do {
        try manager.moveItem(at: coordinatedSource, to: coordinatedDestination)
        coordinator.item(at: coordinatedSource, didMoveTo: coordinatedDestination)
    } catch { operationError = error }
}
if let error = coordinationError ?? operationError as NSError? {
    fputs("Coordinated move failed: \(error)\n", stderr)
    exit(1)
}
print("Coordinated move completed")
