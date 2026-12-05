import Foundation
import Darwin

/// Single-use metadata handoff between the signed Finder extension and its host.
/// Records stay in their shared sandbox; public URL invocation alone cannot
/// manufacture a selection. This is not a file-access grant.
struct FinderUploadInbox: Sendable {
    private let directory: URL
    private static let maximumRecordBytes = FinderUploadRequest.maximumPayloadBytes + 1_024
    private static let lifetime: TimeInterval = 300

    init(directory: URL) { self.directory = directory }

    static func shared() throws -> Self {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic") else {
            throw InboxError.unavailable
        }
        return Self(directory: container.appendingPathComponent("Finder Upload Inbox", isDirectory: true))
    }

    /// Cold-launch intent is captured before Launch Services delivers the URL.
    /// This only controls window presentation; consume still validates authority.
    func hasPendingReceipt(now: Date = Date()) -> Bool {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]) else { return false }
        var hasFresh = false
        for url in urls {
            guard url.pathExtension == "json", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let date = values.contentModificationDate else { continue }
            let age = now.timeIntervalSince(date)
            if abs(age) <= Self.lifetime {
                hasFresh = true
            } else if age > Self.lifetime {
                try? FileManager.default.removeItem(at: url)
            }
        }
        return hasFresh
    }

    /// Writes an exclusive, owner-only record before returning its opaque receipt.
    func submit(files: [URL]) throws -> URL { try submit(files: files, now: Date()) }

    func submit(files: [URL], now: Date) throws -> URL {
        let request = try FinderUploadRequest(files: files)
        let record = Record(id: request.id, created: now, paths: request.files.map(\.path))
        let data = try JSONEncoder().encode(record)
        guard data.count <= Self.maximumRecordBytes else { throw InboxError.invalidRecord }
        let directoryFD = try openDirectory()
        defer { close(directoryFD) }
        pruneExpired(in: directoryFD, now: now)
        let temporary = ".\(request.id.uuidString).pending"
        let name = request.id.uuidString + ".json"
        let fd = openat(directoryFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw InboxError.unavailable }
        defer { close(fd); unlinkat(directoryFD, temporary, 0) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw InboxError.unavailable }
                offset += count
            }
        }
        guard renameat(directoryFD, temporary, directoryFD, name) == 0 else { throw InboxError.unavailable }
        return FinderUploadRequest.receiptURL(id: request.id)
    }

    /// Atomically claims the receipt. Missing, expired or already consumed
    /// records fail closed; malformed claims are also removed rather than replayed.
    func consume(_ url: URL) throws -> FinderUploadRequest { try consume(url, now: Date()) }

    func consume(_ url: URL, now: Date) throws -> FinderUploadRequest {
        let id = try FinderUploadRequest.receiptID(from: url)
        let directoryFD = try openDirectory()
        defer { close(directoryFD) }
        let name = id.uuidString + ".json"
        let claimed = ".\(id.uuidString).\(UUID().uuidString).consuming"
        guard renameat(directoryFD, name, directoryFD, claimed) == 0 else { throw InboxError.missingReceipt }
        defer { unlinkat(directoryFD, claimed, 0) }
        let fd = openat(directoryFD, claimed, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw InboxError.invalidRecord }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= Self.maximumRecordBytes else { throw InboxError.invalidRecord }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw InboxError.invalidRecord }
            if count == 0 { break }
            guard data.count + count <= Self.maximumRecordBytes else { throw InboxError.invalidRecord }
            data.append(contentsOf: buffer.prefix(count))
        }
        let record = try JSONDecoder().decode(Record.self, from: data)
        let age = now.timeIntervalSince(record.created)
        guard record.id == id, age >= 0, age <= Self.lifetime else { throw InboxError.invalidRecord }
        let files = try record.paths.map { path in
            try FinderUploadRequest.validate(path: path)
            return URL(fileURLWithPath: path)
        }
        return try FinderUploadRequest(files: files, id: id)
    }

    private func pruneExpired(in directoryFD: Int32, now: Date) {
        let scanFD = dup(directoryFD)
        guard scanFD >= 0 else { return }
        guard let dir = fdopendir(scanFD) else {
            close(scanFD)
            return
        }
        defer { closedir(dir) }
        let nowSeconds = now.timeIntervalSince1970
        while let entry = readdir(dir) {
            let nameLength = Int(entry.pointee.d_namlen)
            guard nameLength == 41 else { continue }
            let name = withUnsafePointer(to: entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: nameLength + 1) { cString in
                    String(cString: cString)
                }
            }
            guard name.hasSuffix(".json") else { continue }
            let stem = String(name.dropLast(5))
            guard UUID(uuidString: stem) != nil else { continue }
            var info = stat()
            guard fstatat(directoryFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG else { continue }
            let mtime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000.0
            if nowSeconds - mtime > Self.lifetime {
                unlinkat(directoryFD, name, 0)
            }
        }
    }

    private func openDirectory() throws -> Int32 {
        let path = directory.path
        if mkdir(path, 0o700) != 0 && errno != EEXIST { throw InboxError.unavailable }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw InboxError.unavailable }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            close(fd)
            throw InboxError.unavailable
        }
        return fd
    }

    private struct Record: Codable { let id: UUID; let created: Date; let paths: [String] }
    enum InboxError: Error { case unavailable, missingReceipt, invalidRecord }
}
