// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import SideSign

struct WatchArchiveError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct StandaloneWatchArchive {
    let appURL: URL
    let workingDirectory: URL

    private static let maxArchiveSize = 64 * 1024 * 1024
    private static let maxFileSize: Int64 = 64 * 1024 * 1024
    private static let maxExpandedSize: Int64 = 192 * 1024 * 1024
    private static let maxEntries = 4096

    static func inputSize(at url: URL) throws -> Int {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
              (22...maxArchiveSize).contains(size) else {
            throw WatchArchiveError("Выберите ZIP или IPA размером до 64 МБ.")
        }
        return size
    }

    /// The caller owns a fresh, private directory for the entire job.
    static func unpack(_ url: URL, in workingDirectory: URL) throws -> Self {
        let manager = FileManager.default
        let size = try inputSize(at: url)
        let expectedCount = try checkedDirectoryCount(at: url, size: size)
        let archive = try Archive.Reader.open(at: url)
        let entries = try archive.entries()
        guard entries.count == expectedCount else {
            throw WatchArchiveError("Повреждён каталог ZIP.")
        }

        let payload = workingDirectory.appendingPathComponent("stage/Payload", isDirectory: true)
        try manager.createDirectory(at: payload, withIntermediateDirectories: true)
        var appName: String?
        var usesPayload: Bool?
        var seen = Set<String>()
        var expanded: Int64 = 0
        try archive.goToFirstFile()
        repeat {
            let entry = try archive.currentEntry()
            let isDirectory = entry.isDirectory
            var parts = try checkedComponents(entry.filename, directory: isDirectory)
            let hasPayload = parts.first == "Payload"
            guard usesPayload == nil || usesPayload == hasPayload else {
                throw WatchArchiveError("Архив смешивает содержимое Payload и корня.")
            }
            usesPayload = hasPayload
            if hasPayload { parts.removeFirst() }
            let type = (entry.externalAttributes >> 16) & 0o170000
            guard type == 0 || type == (isDirectory ? 0o040000 : 0o100000),
                  !isDirectory || entry.uncompressedSize == 0,
                  entry.compressionMethod == 0 || entry.compressionMethod == 8,
                  entry.compressionMethod != 0 || entry.compressedSize == entry.uncompressedSize,
                  entry.compressedSize <= Int64(size), entry.uncompressedSize <= maxFileSize,
                  expanded + entry.uncompressedSize <= maxExpandedSize else {
                throw WatchArchiveError("Архив содержит неподдерживаемую запись либо превышает лимит распаковки.")
            }
            expanded += entry.uncompressedSize
            let relative = parts.joined(separator: "/")
            let key = relative.precomposedStringWithCanonicalMapping.lowercased()
            guard seen.insert(key).inserted else {
                throw WatchArchiveError("В архиве повторяется путь.")
            }
            guard let root = parts.first else {
                guard hasPayload && isDirectory else { throw WatchArchiveError("Неверный каталог Payload.") }
                continue
            }
            guard root.hasSuffix(".app"), root.count > 4, appName == nil || appName == root,
                  parts.count > 1 || isDirectory else {
                throw WatchArchiveError("Выберите архив с одним приложением Watch в корне или в Payload.")
            }
            appName = root
            let destination = payload.appendingPathComponent(relative, isDirectory: isDirectory)
            if isDirectory {
                try manager.createDirectory(at: destination, withIntermediateDirectories: true)
            } else {
                try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try archive.readCurrentFile()
                guard data.count == Int(entry.uncompressedSize) else { throw WatchArchiveError("Размер файла в ZIP не совпадает.") }
                try data.write(to: destination, options: .withoutOverwriting)
                let mode = entry.posixPermissions & 0o111 == 0 ? 0o644 : 0o755
                try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: destination.path)
            }
        } while archive.goToNextFile()
        guard let appName else { throw WatchArchiveError("В архиве отсутствует приложение Watch.") }
        return Self(appURL: payload.appendingPathComponent(appName, isDirectory: true), workingDirectory: workingDirectory)
    }

    func packageSignedApp() throws -> URL {
        let name = appURL.deletingPathExtension().lastPathComponent
        let output = workingDirectory.appendingPathComponent(name + "-signed.ipa")
        try FileManager.default.zipDirectory(at: workingDirectory.appendingPathComponent("stage"),
                                             to: output, compressionLevel: .fastest)
        return output
    }

    private static func checkedComponents(_ path: String, directory: Bool) throws -> [String] {
        var bytes = path[...]
        if directory && bytes.hasSuffix("/") { bytes = bytes.dropLast() }
        let parts = bytes.split(separator: "/", omittingEmptySubsequences: false)
        guard path.utf8.count <= 2048, parts.count <= 48,
              !path.contains("\\"), !path.contains(":"),
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 245 }) else {
            throw WatchArchiveError("Недопустимый путь в ZIP.")
        }
        return parts.map(String.init)
    }

    /// Bound the central directory before SideSign allocates it. Require all declared records to be parsed.
    private static func checkedDirectoryCount(at url: URL, size: Int) throws -> Int {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = min(size, 65535 + 22)
        try handle.seek(toOffset: UInt64(size - length))
        guard let data = try handle.read(upToCount: length), data.count == length else {
            throw WatchArchiveError("Не удалось прочитать ZIP.")
        }
        func u16(_ i: Int) -> Int { Int(data[i]) | (Int(data[i + 1]) << 8) }
        func u32(_ i: Int) -> Int { u16(i) | (u16(i + 2) << 16) }
        for i in stride(from: length - 22, through: 0, by: -1) where u32(i) == 0x06054b50 {
            let count = u16(i + 10)
            let directorySize = u32(i + 12)
            guard i + 22 + u16(i + 20) == length, u16(i + 4) == 0, u16(i + 6) == 0,
                  count == u16(i + 8), (1...maxEntries).contains(count),
                  (count * 46...4 * 1024 * 1024).contains(directorySize),
                  u32(i + 16) + directorySize == size - length + i else { break }
            return count
        }
        throw WatchArchiveError("Требуется обычный ZIP или IPA с одним приложением и не более 4096 записей.")
    }
}
