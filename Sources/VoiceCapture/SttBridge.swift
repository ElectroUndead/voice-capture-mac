import Foundation
import AVFoundation

enum SttBridge {
    static let port: UInt16 = 18099

    struct HTTPRequest {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    static func parseRequest(_ data: Data) -> HTTPRequest? {
        guard let separator = find(Data([13, 10, 13, 10]), in: data) else { return nil }
        let headerEnd = separator.lowerBound
        let bodyStart = separator.upperBound
        guard let headerText = String(data: data[0..<headerEnd], encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        let contentLength = Int(headers["content-length"] ?? "") ?? 0
        guard data.count >= bodyStart + contentLength else { return nil }
        let body = Data(data[bodyStart..<(bodyStart + contentLength)])
        return HTTPRequest(method: parts[0], path: parts[1], headers: headers, body: body)
    }

    static func boundary(from contentType: String) -> String? {
        guard let range = contentType.range(of: "boundary=") else { return nil }
        var value = String(contentType[range.upperBound...])
        if let semicolon = value.firstIndex(of: ";") { value = String(value[..<semicolon]) }
        return value.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }

    static func find(_ needle: Data, in haystack: Data) -> Range<Int>? {
        let needleBytes = [UInt8](needle)
        let hayBytes = [UInt8](haystack)
        guard !needleBytes.isEmpty, needleBytes.count <= hayBytes.count else { return nil }
        var i = 0
        while i <= hayBytes.count - needleBytes.count {
            if Array(hayBytes[i..<(i + needleBytes.count)]) == needleBytes {
                return i..<(i + needleBytes.count)
            }
            i += 1
        }
        return nil
    }

    static func audioPart(from body: Data, boundary: String) -> Data? {
        guard let nameRange = find(Data("name=\"file\"".utf8), in: body) else { return nil }
        let tail = body[nameRange.upperBound...]
        guard let headerEnd = find(Data([13, 10, 13, 10]), in: tail) else { return nil }
        let contentStart = nameRange.upperBound + headerEnd.upperBound
        let remaining = body[contentStart...]
        guard let end = find(Data("\r\n--\(boundary)".utf8), in: remaining) else { return nil }
        return Data(body[contentStart..<(contentStart + end.lowerBound)])
    }

    static func samples(from audio: Data) throws -> [Float] {
        let ext: String
        if audio.starts(with: Data("RIFF".utf8)) { ext = "wav" }
        else if audio.starts(with: Data([0x1A, 0x45, 0xDF, 0xA3])) { ext = "webm" }
        else if audio.starts(with: Data([0x49, 0x44, 0x33])) || audio.starts(with: Data([0xFF, 0xFB])) { ext = "mp3" }
        else { ext = "m4a" }
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vc-stt-\(UUID().uuidString).\(ext)")
        try audio.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw NSError(domain: "SttBridge", code: 2, userInfo: [NSLocalizedDescriptionKey: "buffer failed"])
        }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(buffer.frameLength)))
    }

    static func response(_ object: [String: Any], status: Int = 200) -> Data {
        let json = (try? JSONSerialization.data(withJSONObject: object, options: []))
            ?? Data("{\"error\":\"serialization\"}".utf8)
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 404: reason = "Not Found"
        default: reason = "Internal Server Error"
        }
        var data = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(json.count)\r\nConnection: close\r\n\r\n".utf8)
        data.append(json)
        return data
    }
}