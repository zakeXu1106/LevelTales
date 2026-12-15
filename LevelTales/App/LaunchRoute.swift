import Foundation

enum LaunchRoute: Equatable {
    case welcome
    case unsupported

    static func resolve(arguments: [String], systemIsAvailable: () -> Bool) -> Self {
        #if DEBUG
        let forceAvailable = arguments.contains("--model-available")
        let forceUnavailable = arguments.contains("--model-unavailable")

        switch (forceAvailable, forceUnavailable) {
        case (true, false): return .welcome
        case (false, true): return .unsupported
        default: break
        }
        #endif

        return systemIsAvailable() ? .welcome : .unsupported
    }
}

struct ProductScope {
    static let current = Self(arguments: ProcessInfo.processInfo.arguments)

    let learningEnabled: Bool
    let localPreview: Bool

    func preferenceKey(_ key: String) -> String {
        localPreview ? "preview." + key : key
    }

    var previewLibraryURL: URL? {
        guard localPreview else { return nil }
        let files = FileManager.default
        let base = try? files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return (base ?? files.temporaryDirectory).appending(path: "ReadAlongPreview.store")
    }

    init(arguments: [String]) {
        learningEnabled = arguments.contains("--enable-learning")
        #if DEBUG
        localPreview = arguments.contains("--local-preview") && !learningEnabled && !arguments.contains("--legacy-launch")
        #else
        localPreview = false
        #endif
    }
}
