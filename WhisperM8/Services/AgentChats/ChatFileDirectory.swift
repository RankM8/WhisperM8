import Foundation
import CryptoKit

/// Ein privater Ordner pro lokaler Chat-ID. Alle Schreibziele sind interne Namen,
/// nie Quellpfade oder Dateinamen aus dem Chat. Der Verzeichnisdeskriptor bleibt
/// bis zum Ende der Transaktion offen, auch bei einem umbenannten Elternordner.
final class ChatFileDirectory {
    typealias Failure = RegieLocalText.Failure
    let url: URL
    private let fd: Int32
    private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
    private let index = "files.json"
    private let maxIndex = 8 * 1024 * 1024

    init(base: URL, chat: UUID, create: Bool = true) throws {
        let parent = open(RegiePreviewPlan.localPath(base.path), Self.flags)
        guard parent >= 0 else { throw Failure.storage }
        defer { close(parent) }
        let root = try Self.child(parent, "chat-files", create: create)
        defer { close(root) }
        fd = try Self.child(root, chat.uuidString, create: create)
        url = base.appendingPathComponent("chat-files/\(chat.uuidString)", isDirectory: true)
    }

    private static func child(_ parent: Int32, _ name: String, create: Bool) throws -> Int32 {
        guard !create || mkdirat(parent, name, 0o700) == 0 || errno == EEXIST else { throw Failure.storage }
        let child = openat(parent, name, flags)
        guard child >= 0 else { throw Failure.storage }
        var s = stat()
        guard fstat(child, &s) == 0, s.st_uid == geteuid(), s.st_mode & 0o077 == 0 else {
            close(child); throw Failure.storage
        }
        return child
    }

    deinit { close(fd) }

    func read(chat: UUID) throws -> ChatFileShelf.State {
        let file = openat(fd, index, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if file < 0, errno == ENOENT { return .init(chat: chat, revision: chat) }
        guard file >= 0 else { throw Failure.storage }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        let s = try RegieLocalText.regular(file)
        guard s.st_nlink == 1, s.st_uid == geteuid(), s.st_mode & 0o077 == 0, s.st_size <= maxIndex,
              let bytes = try handle.read(upToCount: maxIndex + 1), bytes.count == s.st_size,
              let value = try? JSONDecoder().decode(ChatFileShelf.State.self, from: bytes), value.chat == chat,
              value.schema == 1, Set(value.files.map(\.id)).count == value.files.count,
              value.files.allSatisfy({ RegiePreviewPlan.validPath($0.path) }),
              value.undo?.files.allSatisfy({ RegiePreviewPlan.validPath($0.path) }) != false
        else { throw Failure.storage }
        return value
    }

    private func write(_ data: Data, to name: String) throws {
        let new = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard new >= 0 else { throw Failure.storage }
        let file = FileHandle(fileDescriptor: new, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            try file.synchronize()
            try file.close()
        } catch {
            try? file.close(); unlinkat(fd, name, 0); throw Failure.storage
        }
    }

    func save(_ state: ChatFileShelf.State) throws {
        let bytes = try JSONEncoder().encode(state)
        guard bytes.count <= maxIndex else { throw Failure.storage }
        let name = UUID().uuidString + ".new"
        try write(bytes, to: name)
        guard renameat(fd, name, fd, index) == 0 else {
            unlinkat(fd, name, 0); throw Failure.storage
        }
    }

    struct Copy: Codable, Equatable {
        let id: UUID
        let stamp: RegieLocalText.Stamp
    }
    private func filename(_ id: UUID, path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        let safe = ext.utf8.count <= 12 && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return id.uuidString + "." + (safe && !ext.isEmpty ? ext : "txt")
    }
    func location(_ copy: Copy, path: String) -> URL {
        url.appendingPathComponent(filename(copy.id, path: path), isDirectory: false)
    }
    func store(_ data: Data, path: String) throws -> Copy {
        let id = UUID(), name = filename(id, path: path)
        try write(data, to: name)
        let target = try RegieLocalText.Target(url.appendingPathComponent(name, isDirectory: false))
        return Copy(id: id, stamp: target.stamp)
    }
    /// Keine Rekursion, keine Verweise, kein Löschen von ersetzten oder bearbeiteten Kopien.
    func discard(_ copy: Copy, path: String, digest: Data) -> Bool {
        let name = filename(copy.id, path: path)
        var s = stat()
        guard fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { return errno == ENOENT }
        let current = RegieLocalText.Stamp(s)
        guard s.st_mode & S_IFMT == S_IFREG, s.st_uid == geteuid(), s.st_nlink == 1,
              current.device == copy.stamp.device, current.inode == copy.stamp.inode,
              current.bytes == copy.stamp.bytes else { return false }
        // Nur bei geänderter ctime erneut lesen. Auch bei identischen Bytes
        // nie eine inzwischen ersetzte oder mehrfach verlinkte Datei entfernen.
        if current != copy.stamp {
            guard let target = try? RegieLocalText.Target(location(copy, path: path)), target.stamp == current,
                  let bytes = try? RegieLocalText.data(target.url, limit: target.limit, expected: target),
                  Data(SHA256.hash(data: bytes)) == digest,
                  fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW) == 0, RegieLocalText.Stamp(s) == current,
                  s.st_mode & S_IFMT == S_IFREG, s.st_uid == geteuid(), s.st_nlink == 1 else { return false }
        }
        return unlinkat(fd, name, 0) == 0
    }
}

/// Der Chat schreibt nur seine Ausgaben hierhin, nie in den privaten Ablageordner.
/// Eine frei gewählte Umgebungsvariable oder ein gleichnamiger Ordner genügt nicht.
struct ChatPresentationFolder: Codable, Equatable {
    let id: UUID
    let device: dev_t
    let inode: ino_t
    let birth: Int
    let nanos: Int

    static func url(_ id: UUID, parent: URL) -> URL {
        parent.appendingPathComponent("wm8-show-" + id.uuidString, isDirectory: true)
    }
    static func inspect(id: UUID, parent: URL) throws -> Self {
        let path = url(id, parent: parent).path
        let fd = open(path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw RegieLocalText.Failure.changed }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_uid == geteuid(), s.st_mode & 0o777 == 0o700 else { throw RegieLocalText.Failure.changed }
        return Self(id: id, device: s.st_dev, inode: s.st_ino, birth: s.st_birthtimespec.tv_sec, nanos: s.st_birthtimespec.tv_nsec)
    }
    func verified(in parent: URL) -> String? {
        guard (try? Self.inspect(id: id, parent: parent)) == self else { return nil }
        return Self.url(id, parent: parent).path
    }
    static func create(in parent: URL) throws -> Self {
        let id = UUID()
        guard mkdir(url(id, parent: parent).path, 0o700) == 0 else { throw RegieLocalText.Failure.storage }
        return try inspect(id: id, parent: parent)
    }
}
