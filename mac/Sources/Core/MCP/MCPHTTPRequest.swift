import Foundation

/// 从收到的字节里取出一个 HTTP 请求。在闸门和令牌之前就要跑，所以什么样的输入都不能崩、不能无限攒内存。
struct MCPHTTPRequest {
    let method: String
    /// 键一律小写。
    let headers: [String: String]
    let body: Data

    enum Outcome {
        /// 还没收全，接着读。
        case incomplete
        /// 不是能处理的请求；值是要回的状态行。
        case rejected(String)
        case complete(MCPHTTPRequest)
    }

    static let maxHeaderBytes = 32 * 1024
    static let maxBodyBytes = 16 * 1024 * 1024

    static func parse(_ buffer: Data) -> Outcome {
        guard let end = buffer.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A])) else {
            return buffer.count > maxHeaderBytes ? .rejected("431 Request Header Fields Too Large") : .incomplete
        }
        guard buffer.distance(from: buffer.startIndex, to: end.lowerBound) <= maxHeaderBytes else {
            return .rejected("431 Request Header Fields Too Large")
        }
        let headerText = String(data: buffer.subdata(in: buffer.startIndex..<end.lowerBound), encoding: .isoLatin1) ?? ""
        let lines = headerText.components(separatedBy: "\r\n")
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let length = Int(headers["content-length"] ?? "0"), length >= 0 else { return .rejected("400 Bad Request") }
        guard length <= maxBodyBytes else { return .rejected("413 Content Too Large") }
        guard buffer.distance(from: end.upperBound, to: buffer.endIndex) >= length else { return .incomplete }
        let bodyEnd = buffer.index(end.upperBound, offsetBy: length)
        return .complete(MCPHTTPRequest(method: lines.first?.split(separator: " ").first.map(String.init) ?? "", headers: headers,
                                        body: buffer.subdata(in: end.upperBound..<bodyEnd)))
    }
}
