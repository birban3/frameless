import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Saves a confirmed identity check on this phone only: Application Support, encrypted while the phone
/// is locked, excluded from iCloud and computer backups. Nothing is uploaded; nothing personal is logged.
nonisolated enum IdentityStore {
    static let folderName = "IdentityChecks"
    static let jpegQuality: CGFloat = 0.9

    @concurrent
    static func save(_ identity: IdentityData, selfie: UIImage?, front: UIImage?, back: UIImage?) async {
        do {
            let fileManager = FileManager.default
            var root = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent(folderName, isDirectory: true)
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            var noBackup = URLResourceValues()
            noBackup.isExcludedFromBackup = true
            try root.setResourceValues(noBackup)

            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let folder = root.appendingPathComponent(stamp, isDirectory: true)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var files = 1
            try encoder.encode(identity).write(to: folder.appendingPathComponent("identity.json"), options: .completeFileProtection)
            for (name, image) in [("selfie", selfie), ("card-front", front), ("card-back", back)] {
                guard let data = image.flatMap(jpeg) else { continue }
                try data.write(to: folder.appendingPathComponent("\(name).jpg"), options: .completeFileProtection)
                files += 1
            }
            print("[Store] identity check saved on this phone (\(files) files)")
        } catch {
            print("[Store] not saved: \(error)")
        }
    }

    private static func jpeg(_ image: UIImage) -> Data? {
        guard let cgImage = image.cgImage else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
