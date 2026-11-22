import Foundation

/// The developer image that iOS must mount before the location service exists.
/// The app downloads it one time, only when the iPhone does not have it mounted.
protocol DeveloperImage: Sendable {
    var directory: URL { get }
    func isDownloaded() -> Bool
    func download() async throws
}

struct RemoteDeveloperImage: DeveloperImage {
    static let files = ["BuildManifest.plist", "Image.dmg", "Image.dmg.trustcache"]
    static let source = URL(
        string:
            "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage/main/PersonalizedImages/Xcode_iOS_DDI_Personalized/"
    )!

    var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DeveloperImage", isDirectory: true)
    }

    func isDownloaded() -> Bool {
        Self.files.allSatisfy {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
    }

    func download() async throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for name in Self.files {
                let target = directory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: target.path) { continue }
                let (file, response) = try await URLSession.shared.download(
                    from: Self.source.appendingPathComponent(name))
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw LinkError(code: "image", detail: "download \(name)")
                }
                try FileManager.default.moveItem(at: file, to: target)
            }
        } catch let error as LinkError {
            throw error
        } catch {
            throw LinkError(code: "image", detail: error.localizedDescription)
        }
    }
}
