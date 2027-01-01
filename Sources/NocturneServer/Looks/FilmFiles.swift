import Foundation

/// Small pictures of a film, 30 on a sheet.
struct FilmStrip: Codable, Equatable, Sendable {
    let width: Int
    let height: Int
    let across: Int
    let down: Int
    /// Where in the film each picture is, in seconds.
    let times: [Double]

    var isSensible: Bool {
        width > 0 && height > 0 && across > 0 && down > 0 && !times.isEmpty && times.allSatisfy { $0.isFinite && $0 >= 0 } && zip(times, times.dropFirst()).allSatisfy(<)
    }
    var sheets: Int { (times.count + across * down - 1) / (across * down) }
}

/// What one pass over a film leaves on the drive, next to the database: the numbers of its faces and its sheets.
///
/// Everything is named after the film and after its own bytes, so that a new one never changes an old one.
struct FilmFiles: Sendable {
    let folder: URL
    private var faces: URL { folder.appendingPathComponent("faces") }
    private var strips: URL { folder.appendingPathComponent("strips") }
    private func faces(_ id: String, _ tag: String) -> URL { faces.appendingPathComponent("\(id)-\(tag)") }
    private func sheet(_ id: String, _ tag: String, _ number: Int) -> URL { strips.appendingPathComponent("\(id)-\(tag)/\(number).webp") }

    /// The tag of a strip is made of its list and all of its sheets: two copies of a film can have the same times.
    static func tag(_ list: Data, _ sheets: [Data]) -> String { ClientPictures.tag(sheets.reduce(into: list) { $0.append($1) }) }

    func write(faces data: Data, _ id: String) throws -> String {
        let tag = ClientPictures.tag(data)
        try FileManager.default.createDirectory(at: faces, withIntermediateDirectories: true)
        try data.write(to: faces(id, tag), options: .atomic)
        return tag
    }

    func write(sheets: [Data], _ id: String, _ tag: String) throws {
        try FileManager.default.createDirectory(at: sheet(id, tag, 0).deletingLastPathComponent(), withIntermediateDirectories: true)
        for (number, data) in sheets.enumerated() { try data.write(to: sheet(id, tag, number), options: .atomic) }
    }

    func readFaces(_ id: String, _ tag: String) -> Data? { try? Data(contentsOf: faces(id, tag)) }
    func readSheet(_ id: String, _ tag: String, _ number: Int) -> Data? { try? Data(contentsOf: sheet(id, tag, number)) }

    /// Removes everything that belongs to nothing any more.
    /// - Parameter keep: "film-tag" of what is still in use.
    func sweep(keep: Set<String>) throws {
        for folder in [faces, strips] where FileManager.default.fileExists(atPath: folder.path) {
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where !keep.contains(file.lastPathComponent) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }
}
