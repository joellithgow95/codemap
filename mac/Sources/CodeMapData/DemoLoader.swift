import CodeMapCore
import Foundation

public enum DemoLoaderError: Error, Sendable, LocalizedError {
    case unreadableFile(URL, String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let url, let reason):
            return "Could not read map document at \(url.path): \(reason)"
        case .decodingFailed(let reason):
            return "Could not decode map document JSON: \(reason)"
        }
    }
}

public enum DemoLoader: Sendable {
    public static func load(from url: URL) throws -> MapDocument {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw DemoLoaderError.unreadableFile(url, error.localizedDescription)
        }
        return try load(data: data)
    }

    public static func load(data: Data) throws -> MapDocument {
        do {
            return try JSONDecoder().decode(MapDocument.self, from: data)
        } catch {
            throw DemoLoaderError.decodingFailed(error.localizedDescription)
        }
    }
}
