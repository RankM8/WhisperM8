import Foundation
import CryptoKit
import CoreGraphics
import UniformTypeIdentifiers

/// Metadaten und Inhalt stammen aus demselben, lokal geöffneten regulären Objekt.
/// Keine Auflösung fremder Symlinks, auch nicht in einem Elternverzeichnis.
enum RegieLocalText {
    enum Failure: Error {
        case unsupported, tooLarge, changed, missing, sensitive, storage, stale, format, encoding, image, denied

        var offersFinder: Bool {
            switch self {
            case .tooLarge, .format, .encoding, .image: return true
            default: return false
            }
        }
    }

    static func openFailure() -> Failure {
        switch errno {
        case ENOENT: return .missing
        case EACCES, EPERM: return .denied
        case ELOOP: return .sensitive
        default: return .unsupported
        }
    }
    static let byteLimit = 512 * 1024
    static let imageLimit = 24 * 1024 * 1024

    struct Stamp: Codable, Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanos: Int
        let bytes: Int64
        init(_ s: stat) {
            device = s.st_dev; inode = s.st_ino
            seconds = s.st_ctimespec.tv_sec; nanos = s.st_ctimespec.tv_nsec
            bytes = s.st_size
        }
    }

    struct Target: Equatable {
        let url: URL
        let stamp: Stamp
        let directOwner: Bool

        init(_ url: URL) throws {
            guard url.isFileURL, (url.host ?? "").isEmpty, RegiePreviewPlan.validPath(url.path) else { throw Failure.unsupported }
            let path = RegiePreviewPlan.localPath(url.path)
            guard RegiePreviewPlan.localLocation(path), RegiePreviewPlan.onLocalVolume(path) else { throw Failure.unsupported }
            let fd = open(path, O_EVTONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw RegieLocalText.openFailure() }
            defer { close(fd) }
            let info = try RegieLocalText.regular(fd)
            var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(fd, F_GETPATH, &name) == 0 else { throw Failure.changed }
            let actual = String(cString: name)
            guard path == actual, RegiePreviewPlan.validPath(actual) else { throw Failure.changed }
            self.url = URL(fileURLWithPath: actual, isDirectory: false)
            stamp = Stamp(info)
            directOwner = info.st_uid == geteuid() && info.st_nlink == 1
                && info.st_flags & UInt32(UF_HIDDEN | SF_DATALESS) == 0 && Self.ordinaryFinderFile(fd)
        }

        /// Finder-Aliasse sind oft reguläre Dateien ohne besondere Endung.
        /// Die Finder-Flags am offenen Objekt lesen, ohne ein Ziel aufzulösen.
        private static func ordinaryFinderFile(_ fd: Int32) -> Bool {
            var info = [UInt8](repeating: 0, count: 32)
            let length = fgetxattr(fd, "com.apple.FinderInfo", &info, info.count, 0, 0)
            if length < 0 { return errno == ENOATTR || errno == ENOTSUP }
            // Finder-Flags in Big Endian: Alias 0x8000, unsichtbar 0x4000.
            return length == 32 && info[8] & 0xc0 == 0
        }

        var isImage: Bool { RegieMedia.images.contains(url.pathExtension.lowercased()) }
        var limit: Int { isImage ? imageLimit : byteLimit }
    }

    static func regular(_ fd: Int32) throws -> stat {
        var info = stat(), fs = statfs()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              fstatfs(fd, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL | MNT_AUTOMOUNTED) == UInt32(MNT_LOCAL) else { throw Failure.unsupported }
        return info
    }

    static func data(_ url: URL, limit: Int, expected: Target? = nil) throws -> Data {
        let target = try Target(url)
        if let expected, target != expected { throw Failure.changed }
        guard target.directOwner else { throw Failure.unsupported }
        let fd = open(target.url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw openFailure() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        let info = try regular(fd)
        guard Stamp(info) == target.stamp, info.st_nlink == 1 else { throw Failure.changed }
        guard info.st_size <= limit else { throw Failure.tooLarge }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count == info.st_size, try Stamp(regular(fd)) == target.stamp,
              try Target(url) == target else { throw Failure.changed }
        return data
    }

    static func read(_ url: URL, expected: Target? = nil) throws -> String {
        let data = try data(url, limit: byteLimit, expected: expected)
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { throw Failure.unsupported }
        return text
    }
}

struct ChatFileContent {
    let target: RegieLocalText.Target
    let digest: Data
    var text: String?
    var image: CGImage?
    /// Breite und Höhe des Originals, wie es aufrecht zu sehen ist.
    var pixels: [Int]?

    static func digest(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }

    init(target: RegieLocalText.Target, bytes: Data, thumbnail: Bool = false) throws {
        self.target = target
        digest = Self.digest(bytes)
        if target.isImage {
            do { image = try RegieMedia.photo(bytes, maxPixelSize: thumbnail ? 64 : 2048) }
            catch { throw RegieLocalText.Failure.image }
            pixels = RegieMedia.pixels(bytes)
        } else {
            guard !bytes.contains(0), let string = String(data: bytes, encoding: .utf8) else { throw RegieLocalText.Failure.encoding }
            guard ClipboardSecretMasker.mask(string).maskedCount == 0,
                  string.range(of: #"(?i)-----BEGIN [^\n]*PRIVATE KEY|\b(?:password|passwort|passwd|token|api[_-]?key|secret|authorization)["']?\s*[:=]\s*\S"#, options: .regularExpression) == nil
            else { throw RegieLocalText.Failure.sensitive }
            text = string
        }
    }
}

struct RegiePreviewPlan: Equatable {
    let target: RegieLocalText.Target
    private static let documents: Set<String> = [
        "md", "markdown", "txt", "html", "htm", "css", "swift", "js", "ts", "jsx", "tsx", "py", "csv",
        "json", "jsonl", "xml", "yaml", "yml", "toml", "log", "rst", "sql", "sh", "zsh", "diff", "patch", "tsv", "mdx"
    ]

    var supported: Bool {
        let ext = target.url.pathExtension.lowercased()
        if target.isImage || Self.documents.contains(ext) { return true }
        if ext.isEmpty { return ["readme", "license", "makefile", "dockerfile"].contains(target.url.lastPathComponent.lowercased()) }
        return UTType(filenameExtension: ext)?.conforms(to: .text) == true
    }

    static func validPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains("//") && path.utf8.count < Int(PATH_MAX)
            && path.rangeOfCharacter(from: .controlCharacters) == nil
            && !path.split(separator: "/").contains("..")
    }

    /// Nur die beiden festen System-Aliase zulassen. Keine frei auflösbaren Links.
    static func localPath(_ path: String) -> String {
        let clean = path.replacingOccurrences(of: "/./", with: "/")
        return clean.hasPrefix("/tmp/") || clean.hasPrefix("/var/") ? "/private" + clean : clean
    }
    static func localLocation(_ path: String) -> Bool {
        guard validPath(path) else { return false }
        if temporary(path) { return true }
        // System- und Automount-Pfade nicht einmal zur Typbestimmung öffnen.
        let reserved = ["dev", "etc", "private", "net", "network", "home", "system", "library", "cores", "automount", "var"]
        guard let root = path.split(separator: "/").first else { return false }
        return !reserved.contains(root.lowercased())
    }

    /// Schon vor dem ersten Öffnen Netzfreigaben und Automounts ausschließen.
    /// Feste Mount-Tabelle ohne Aktualisierung abrufen, danach den echten Deskriptor prüfen.
    static func onLocalVolume(_ path: String) -> Bool {
        var entries: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&entries, MNT_NOWAIT)
        guard let entries, count > 0 else { return false }
        defer { free(entries) }
        return onLocalVolume(path, mounts: (0..<Int(count)).lazy.map { offset in
            var mount = entries[offset]
            let name = withUnsafeBytes(of: &mount.f_mntonname) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            return (name, mount.f_flags)
        })
    }

    static func onLocalVolume(_ path: String, mounts: some Sequence<(String, UInt32)>) -> Bool {
        var best = 0, allowed = false
        let normalized = path.lowercased()
        for (mount, flags) in mounts {
            let name = mount.lowercased()
            guard !name.isEmpty, name.utf8.count > best,
                  name == "/" || normalized == name || normalized.hasPrefix(name + "/") else { continue }
            best = name.utf8.count
            allowed = flags & UInt32(MNT_LOCAL | MNT_AUTOMOUNTED) == UInt32(MNT_LOCAL)
                && (!normalized.hasPrefix("/volumes/") || name.hasPrefix("/volumes/"))
        }
        return allowed
    }
    static func temporary(_ path: String) -> Bool {
        path.hasPrefix("/private/tmp/") || path.hasPrefix("/private/var/folders/")
    }
    /// Auch Finder-versteckte Eltern ohne Punkt im Namen nicht stillschweigend freigeben.
    static func visibleParents(_ path: String) -> Bool {
        var parent = (path as NSString).deletingLastPathComponent
        while !["/", "/private", "/private/var", "/Volumes", ""].contains(parent) {
            let fd = open(parent, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else { return false }
            var info = stat()
            let visible = fstat(fd, &info) == 0 && info.st_flags & UInt32(UF_HIDDEN) == 0
            close(fd)
            if !visible { return false }
            parent = (parent as NSString).deletingLastPathComponent
        }
        return true
    }
    private static let protectedNames: Set<String> = [
        "library", "keychains", "chat-files", "auth.json", "config.json", "login data", "wallet.dat",
        "known_hosts", "authorized_keys", "netrc", "shadow", "passwd"
    ]
    private static let protectedFragments = [
        "secret", "credential", "password", "passwort", "passwd", "token", "privat", "api_key", "apikey", "api-key",
        "id_rsa", "id_ed25519", "cookie", "keychain", "zugangsdaten", "id_ecdsa", "passphrase", "recovery-code",
        "kubeconfig", "access_key"
    ]
    private static let protectedExtensions: Set<String> = [
        "key", "pem", "p12", "pfx", "kdbx", "env", "cer", "mobileprovision", "jks", "gpg", "p8", "ppk", "ovpn",
        "keychain-db", "webloc", "inetloc", "fileloc", "alias", "url", "lnk", "bookmark"
    ]

    static func ordinary(_ path: String) -> Bool {
        let lower = path.lowercased()
        guard !protectedExtensions.contains((lower as NSString).pathExtension) else { return false }
        let parts = lower.split(separator: "/").dropFirst(path.hasPrefix("/private/") ? 1 : 0)
        return !parts.contains { part in
            part.hasPrefix(".") || protectedNames.contains(String(part)) || protectedFragments.contains { part.contains($0) }
        }
    }

    /// Die bewusste Einzelanforderung ist der Anlass zum Prüfen. Der Ordner
    /// oder ein früherer Erfolg sind nie eine Freigabe für nachfolgende Lesevorgänge.
    static func prepare(path: String, output: String? = nil) throws -> Self {
        let clean = localPath(path)
        guard validPath(path), ordinary(clean) else { throw RegieLocalText.Failure.sensitive }
        let target = try RegieLocalText.Target(URL(fileURLWithPath: clean, isDirectory: false))
        let actual = target.url.path
        guard target.directOwner, ordinary(actual), visibleParents(actual) else { throw RegieLocalText.Failure.sensitive }
        if actual.lowercased().contains("/wm8-show-") {
            guard let output, actual.hasPrefix(output + "/") else { throw RegieLocalText.Failure.sensitive }
        }
        return Self(target: target)
    }
}
