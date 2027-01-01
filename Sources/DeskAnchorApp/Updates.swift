import AppKit
import CryptoKit
import UniformTypeIdentifiers
import WorkspaceCore

extension AppStore {
    static var installedVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    func checkForUpdates() {
        guard !busy, !preview else { return }
        showWindow()
        run {
            self.status = "Verifico la disponibilità di aggiornamenti…"
            guard let installed = Self.installedVersion else {
                throw WorkspaceError.unavailable("Impossibile leggere la versione di DeskAnchor.")
            }
            let release = try await DeskAnchorRelease.latest()
            try Task.checkCancellation()
            let alert = NSAlert()
            guard try release.isNewer(than: installed) else {
                alert.messageText = "DeskAnchor è aggiornato"
                alert.informativeText = "Versione installata \(installed)."
                alert.addButton(withTitle: "OK")
                alert.runModal()
                return "DeskAnchor è aggiornato."
            }

            alert.messageText = "DeskAnchor \(release.version) è disponibile"
            alert.informativeText = "Hai la versione \(installed). Puoi scaricare lo ZIP da GitHub e installare l’aggiornamento manualmente."
            alert.addButton(withTitle: "Scarica…")
            alert.addButton(withTitle: "Annulla")
            guard alert.runModal() == .alertFirstButtonReturn else { throw CancellationError() }

            let panel = NSSavePanel()
            panel.allowedContentTypes = [.zip]
            panel.nameFieldStringValue = release.archiveName
            panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            guard panel.runModal() == .OK, let destination = panel.url else { throw CancellationError() }
            self.status = "Scarico e verifico DeskAnchor \(release.version)…"
            try await release.download(to: destination)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            return "DeskAnchor \(release.version) scaricato e verificato."
        }
    }
}

struct DeskAnchorRelease: Decodable {
    private struct Asset: Decodable {
        let name: String
        let size: Int
    }

    let version: String
    private let assets: [Asset]
    private enum CodingKeys: String, CodingKey {
        case version = "tag_name"
        case assets
    }

    var archiveName: String { "DeskAnchor-\(version)-macos-universal.zip" }

    static func latest() async throws -> Self {
        let url = URL(string: "https://api.github.com/repos/leonardosolari/DeskAnchor/releases/latest")!
        let data = try await fetch(url)
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func isNewer(than installed: String) throws -> Bool {
        func components(_ value: String) throws -> [Int] {
            let parts = value.split(separator: ".", omittingEmptySubsequences: false)
            let numbers = parts.compactMap { Int($0) }
            guard parts.count == 3, numbers.count == 3, parts.allSatisfy({ $0.allSatisfy(\.isNumber) }) else {
                throw WorkspaceError.invalid("Formato della versione non valido.")
            }
            return numbers
        }
        return try components(installed).lexicographicallyPrecedes(components(version))
    }

    func download(to destination: URL) async throws {
        let checksumName = archiveName + ".sha256"
        guard let archive = assets.first(where: { $0.name == archiveName }),
              assets.contains(where: { $0.name == checksumName }) else {
            throw WorkspaceError.unavailable("La versione pubblicata è priva dello ZIP o del checksum SHA-256.")
        }
        let base = URL(string: "https://github.com/leonardosolari/DeskAnchor/releases/download/")!
            .appendingPathComponent(version)
        let checksum = try await Self.fetch(base.appendingPathComponent(checksumName))
        let (temporary, response) = try await URLSession.shared.download(from: base.appendingPathComponent(archiveName))
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Self.validate(response)
        let data = try Data(contentsOf: temporary, options: .mappedIfSafe)
        try save(data, checksum: checksum, expectedSize: archive.size, to: destination)
    }

    func save(_ data: Data, checksum: Data, expectedSize: Int, to destination: URL) throws {
        let fields = String(decoding: checksum, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == expectedSize, fields.count == 2,
              fields[0].lowercased() == digest, fields[1] == archiveName else {
            throw WorkspaceError.invalid("Verifica SHA-256 fallita. Riprova a scaricare l’aggiornamento.")
        }
        try Task.checkCancellation()
        try data.write(to: destination, options: .atomic)
    }

    private static func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        try validate(response)
        return data
    }

    private static func validate(_ response: URLResponse) throws {
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw WorkspaceError.unavailable("GitHub non ha restituito l’aggiornamento. Riprova più tardi.")
        }
    }
}
