import Foundation

enum CodaPaths {
    static var applicationSupport: URL {
        #if DEBUG
        if let path = Bundle.main.object(forInfoDictionaryKey: "CodaTestingDirectory") as? String {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(CodaIdentity.namespace, isDirectory: true)
    }

    static var imageCache: URL {
        #if DEBUG
        if isOfflineUITest { return applicationSupport.appendingPathComponent("images", isDirectory: true) }
        #endif
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(CodaIdentity.namespace + "/images", isDirectory: true)
    }

    /// Beside the image cache rather than inside it, which prunes by its own rules.
    static var motionCovers: URL {
        networkCache.appendingPathComponent("motion-covers", isDirectory: true)
    }

    static var isOfflineUITest: Bool {
        #if DEBUG
        return Bundle.main.object(forInfoDictionaryKey: "CodaTestingDirectory") is String
            && Bundle.main.object(forInfoDictionaryKey: "CodaOfflineUITest") as? Bool == true
        #else
        return false
        #endif
    }

    static var networkCache: URL {
        if isOfflineUITest { return applicationSupport.appendingPathComponent("network-cache") }
        let identifier = CodaIdentity.namespace
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(identifier, isDirectory: true)
    }

    /// Where downloaded songs live under readable names: on iOS a folder in
    /// Documents, which the Files app shows under On My iPhone ▸ Coda; on
    /// the Mac a folder in Music. Files the user drops there are recognised
    /// as local music on the next library scan.
    static var publicDownloads: URL? {
        if isOfflineUITest { return nil }
        #if os(iOS)
        let parent = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #else
        let parent = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(CodaIdentity.syncDirectoryName, isDirectory: true)
        #endif
        // A folder made under another interface language stays in use.
        for name in ["下载", "Downloads"] {
            let url = parent.appendingPathComponent(name, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return parent.appendingPathComponent(String(localized: "下载"), isDirectory: true)
    }

    static var storageRoots: [URL] {
        if isOfflineUITest { return [applicationSupport] }
        #if os(iOS)
        // These are inside this app's sandbox, including preferences,
        // URLSession data and any update IPA saved to Files.
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)
            + FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
            + [FileManager.default.temporaryDirectory]
        #else
        return [applicationSupport, networkCache]
        #endif
    }
}
