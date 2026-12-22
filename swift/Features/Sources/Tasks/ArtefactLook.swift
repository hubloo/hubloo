import AVFoundation
import DesignSystem
import Kit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// ArtefactLook makes what a tile shows of a file: the start of a text, else the picture the Finder
/// shows of it.
enum ArtefactLook {
    /// size is the box a picture is made for, in points: as wide as the widest tile, and tall enough
    /// for the page of a document.
    private static let size = CGSize(width: 320, height: 440)
    /// textBytes and textLines are how much of a text is read, and shown.
    private static let textBytes = 2048
    private static let textLines = 12

    /// make is the look of the file of an artefact, nil when the Mac makes none but its icon.
    static func make(of artefact: Hubloo_V1_Artefact, scale: CGFloat) async -> FileLook? {
        guard !artefact.path.isEmpty else { return nil }
        let url = URL(filePath: artefact.path)
        if artefact.kind == .file, isText(url) {
            return await Task.detached { start(of: url) }.value.map(FileLook.text)
        }
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
        guard let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else {
            return nil
        }
        let picture = Image(decorative: made.cgImage, scale: scale)
        switch artefact.kind {
        case .image: return .picture(picture)
        case .video: return .video(picture, length: await length(of: url))
        default: return .page(picture)
        }
    }

    /// isText says a file reads as it is written: a page of the web or a rich text shows its marks
    /// instead.
    static func isText(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .text) && !type.conforms(to: .html) && !type.conforms(to: .rtf)
    }

    /// start is the first lines of a text, nil when it holds none or is not in UTF-8.
    static func start(of url: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: textBytes) else { return nil }
        // The bytes read may end within a character, which takes four at most.
        let text = (0...3).lazy.compactMap { String(bytes: data.dropLast($0), encoding: .utf8) }.first ?? ""
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let start = lines.prefix(textLines).joined(separator: "\n").trimmingCharacters(in: .newlines)
        return start.isEmpty ? nil : start
    }

    /// length is how long a video lasts, as a player writes it: "0:42".
    private static func length(of url: URL) async -> String? {
        guard let duration = try? await AVURLAsset(url: url).load(.duration), duration.isNumeric else { return nil }
        return Duration.seconds(duration.seconds).formatted(.time(pattern: .minuteSecond))
    }
}
