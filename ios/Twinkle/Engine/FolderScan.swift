import Foundation

/// Lists the files inside a picked folder with the folder path each one should land in on the
/// receiver ("Trip/Day 1"), so the receiver rebuilds the same structure.
enum FolderScan {
    struct Entry: Equatable {
        let url: URL
        /// "/"-separated folder path relative to the transfer root, starting with the folder's own name.
        let path: String
        let size: Int64
    }

    struct TooManyFiles: Error, Equatable {
        let limit: Int
    }

    /// Hidden files and the insides of packages are skipped. Throws when there are more than `limit` files.
    static func files(in folder: URL, limit: Int = Receiver.maxFiles) throws -> [Entry] {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        let rootComponents = root.pathComponents
        let rootName = folder.lastPathComponent
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var out: [Entry] = []
        for case let url as URL in walker {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            if out.count >= limit { throw TooManyFiles(limit: limit) }
            let parent = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().pathComponents
            let inner = parent.count >= rootComponents.count && Array(parent.prefix(rootComponents.count)) == rootComponents
                ? Array(parent.dropFirst(rootComponents.count)) : []
            let path = ([rootName] + inner).joined(separator: "/")
            out.append(Entry(url: url, path: path, size: Int64(values?.fileSize ?? 0)))
        }
        return out.sorted { ($0.path, $0.url.lastPathComponent) < ($1.path, $1.url.lastPathComponent) }
    }
}
