import CoreGraphics
import Foundation
import ImageIO

/// 换一个新进程认字。macOS 27 的文字识别在给神经网络引擎编译完模型之后，偶尔会让整个进程从此认不出任何字
/// （`CRImageReaderError 1`，日志是 E5RT Code 13；换语言、换 CPU、等一会儿都没用），新进程里又是好的（2026-12-21 实测，约六次里一次）。
/// 所以进程内认字报错后，用自己的可执行文件带上参数再起一份来认；图走管道，不落盘。
enum TextRecognizerHelper {
    private static let flag = "--recognize-text"
    /// 新装的版本第一次认字要编译模型，可能要几十秒。
    private static let timeout: TimeInterval = 50

    struct Request: Codable {
        var languages: [String]
        /// nil = 要拼好版面的整段文字；有 = 要一段段带位置的，分这么多块认。
        var columns: Int?
        var rows: Int?
    }

    struct Response: Codable {
        var result: TextRecognizer.Result?
        var pieces: [TextRecognizer.Piece]?
    }

    /// App 入口最先调：是来认字的就认完退出，不建 App。
    static func runIfAsked() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, arguments[1] == flag else { return }
        guard let request = try? JSONDecoder().decode(Request.self, from: Data(arguments[2].utf8)),
              let source = CGImageSourceCreateWithData(FileHandle.standardInput.readDataToEndOfFile() as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { exit(2) }
        var response = Response()
        if let columns = request.columns, let rows = request.rows {
            response.pieces = TextRecognizer.piecesHere(image, languages: request.languages, columns: columns, rows: rows)
        } else {
            response.result = TextRecognizer.recognizeHere(image, languages: request.languages)
        }
        guard response.pieces != nil || response.result != nil, let data = try? JSONEncoder().encode(response) else { exit(3) }
        FileHandle.standardOutput.write(data)
        exit(0)
    }

    /// 后台线程调。失败返回 nil。新进程也可能赶上编译模型、当场失效（实测遇到过），再换一个就好：最多试两次。
    static func run(_ request: Request, image: CGImage) -> Response? {
        guard let input = encoded(image) else { return nil }
        return runOnce(request, input: input) ?? runOnce(request, input: input)
    }

    private static func runOnce(_ request: Request, input: Data) -> Response? {
        guard let executable = Bundle.main.executableURL,
              let argument = (try? JSONEncoder().encode(request)).map({ String(decoding: $0, as: UTF8.self) }) else { return nil }
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = executable
        process.arguments = [flag, argument]
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        // 它要是半路退了，写管道不能把我们自己也带走。
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard (try? process.run()) != nil else { return nil }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer { watchdog.cancel() }
        try? stdin.fileHandleForWriting.write(contentsOf: input)
        try? stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return try? JSONDecoder().decode(Response.self, from: output)
    }

    /// 不压缩的 TIFF：编码快，只在两个进程之间传一下。
    private static func encoded(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
