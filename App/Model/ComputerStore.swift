import Foundation
import Observation
import UIKit

/// Saved computers in a JSON file, plus a screenshot of each one's last session.
@Observable
final class ComputerStore {
    private(set) var computers: [SavedComputer] = []
    private var thumbnails: [UUID: UIImage] = [:]

    private let fileURL: URL
    private let thumbnailsURL: URL

    init(directory: URL = URL.applicationSupportDirectory) {
        fileURL = directory.appending(path: "computers.json")
        thumbnailsURL = directory.appending(path: "Thumbnails", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: thumbnailsURL, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([SavedComputer].self, from: data) {
            computers = decoded
        }
    }

    func save(_ computer: SavedComputer) {
        if let index = computers.firstIndex(where: { $0.id == computer.id }) {
            computers[index] = computer
        } else {
            computers.append(computer)
        }
        persist()
    }

    func delete(_ computer: SavedComputer) {
        computers.removeAll { $0.id == computer.id }
        thumbnails[computer.id] = nil
        try? FileManager.default.removeItem(at: thumbnailURL(for: computer.id))
        PasswordVault.setPassword(nil, for: computer.id)
        persist()
    }

    func markConnected(_ id: UUID) {
        guard let index = computers.firstIndex(where: { $0.id == id }) else { return }
        computers[index].lastConnected = .now
        persist()
    }

    func thumbnail(for id: UUID) -> UIImage? {
        if let cached = thumbnails[id] { return cached }
        guard let image = UIImage(contentsOfFile: thumbnailURL(for: id).path(percentEncoded: false)) else { return nil }
        thumbnails[id] = image
        return image
    }

    func setThumbnail(_ image: CGImage, for id: UUID) {
        let uiImage = UIImage(cgImage: image)
        thumbnails[id] = uiImage
        if let data = uiImage.jpegData(compressionQuality: 0.8) {
            try? data.write(to: thumbnailURL(for: id), options: .atomic)
        }
    }

    private func thumbnailURL(for id: UUID) -> URL {
        thumbnailsURL.appending(path: "\(id.uuidString).jpg")
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(computers)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
        } catch {
            assertionFailure("Could not save computers: \(error)")
        }
    }
}
