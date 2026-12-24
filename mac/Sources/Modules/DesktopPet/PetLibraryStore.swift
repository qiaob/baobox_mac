import Foundation

/// 从 3D 素材库下载安装形象（设计见 docs/desktop-pet/LIBRARY.md）。一次装一个。
/// 先写进隐藏的暂存目录、确认模型读得出来，才换掉 `Pets/3dr-<编号>/`；中途失败，原来装的不受影响。
@MainActor
final class PetLibraryStore: ObservableObject {
    static let shared = PetLibraryStore()

    enum State: Equatable {
        case idle
        case working(progress: Double)
        /// 指向的文件夹里不止一个模型，等用户选。
        case choosing([PetLibrary.Model])
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var installed: [PetLibrary.Installed] = []

    var isWorking: Bool {
        if case .working = state { return true }
        return false
    }

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    /// 清单约 0.5 MB，进度条给它前面这一段。
    private static let catalogShare = 0.2

    private init() {
        refresh()
    }

    func refresh() {
        installed = PetLibrary.installed(in: PetPackageLoader.userPetsDirectory)
    }

    /// `text`：用户填的路径 / 链接。装好返回 true（要用户选的不算）。
    func install(_ text: String) async -> Bool {
        guard !isWorking else { return false }
        state = .working(progress: 0)
        do {
            let reference = try PetLibrary.parse(text)
            let data = try await fetch(PetLibrary.catalogPath, progress: 0...Self.catalogShare)
            let models = try await Task.detached(priority: .userInitiated) {
                try PetLibrary.models(for: reference, in: PetLibrary.decodeCatalog(data))
            }.value
            if models.count == 1 {
                try await install(models[0])
                return true
            }
            state = .choosing(models)
        } catch {
            fail(error)
        }
        return false
    }

    /// 从几个里选好了一个。
    func choose(_ model: PetLibrary.Model) async -> Bool {
        guard !isWorking else { return false }
        state = .working(progress: Self.catalogShare)
        do {
            try await install(model)
            return true
        } catch {
            fail(error)
            return false
        }
    }

    func cancelChoice() {
        if case .choosing = state { state = .idle }
    }

    func delete(_ item: PetLibrary.Installed) {
        guard !isWorking else { return }
        do {
            try FileManager.default.removeItem(at: PetPackageLoader.userPetsDirectory.appendingPathComponent(item.id, isDirectory: true))
        } catch {
            state = .failed(error.localizedDescription)
        }
        refresh()
        PetController.shared.reloadCharacter()
    }

    // MARK: - 下载安装

    private func install(_ model: PetLibrary.Model) async throws {
        let data = try await fetch(model.file, progress: Self.catalogShare...1)
        let pets = PetPackageLoader.userPetsDirectory
        let staging = pets.appendingPathComponent(".download-" + model.folder, isDirectory: true)
        let destination = pets.appendingPathComponent(model.folder, isDirectory: true)
        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            defer { try? fm.removeItem(at: staging) }
            try? fm.removeItem(at: staging)
            guard PetLibrary.isCompleteGLB(data) else { throw PetLibrary.Failure.unreadable }
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let file = staging.appendingPathComponent(model.localFile)
            try data.write(to: file)
            try PetLibrary.manifest(for: model).write(to: staging.appendingPathComponent("pet.json"))
            guard let loaded = try? GLTFLoader.load(contentsOf: file) else { throw PetLibrary.Failure.unreadable }
            guard !loaded.clips.isEmpty else { throw PetLibrary.Failure.notAnimated }
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: destination)
            }
        }.value
        state = .idle
        refresh()
        // 装就是想用它：直接换上。
        PetController.shared.selectCharacter(model.folder, reload: true, filesReplaced: true)
    }

    private func fail(_ error: Error) {
        switch error {
        case PetLibrary.Failure.otherSource: state = .failed(L("pet.library.error.otherSource"))
        case PetLibrary.Failure.notFound: state = .failed(L("pet.library.error.notFound"))
        case PetLibrary.Failure.notAnimated: state = .failed(L("pet.library.error.notAnimated"))
        case PetLibrary.Failure.unreadable: state = .failed(L("pet.library.error.unreadable"))
        default: state = .failed(error.localizedDescription)
        }
    }

    /// 一个源连不上 / 返回非 200 就换下一个；全部失败抛最后一个错误。
    private func fetch(_ path: String, progress range: ClosedRange<Double>) async throws -> Data {
        var lastError: Error = PetPackError.failed
        let escaped = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        for base in PetLibrary.mirrors {
            guard let url = URL(string: base + escaped) else { continue }
            let observer = PetDownloadProgress { [weak self] fraction in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.isWorking else { return }
                        self.state = .working(progress: range.lowerBound + (range.upperBound - range.lowerBound) * fraction)
                    }
                }
            }
            do {
                let (data, response) = try await session.data(from: url, delegate: observer)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else { throw PetPackError.http(status) }
                return data
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}

/// 盯着一次下载的进度（0…1）。
private final class PetDownloadProgress: NSObject, URLSessionTaskDelegate {
    private let report: (Double) -> Void
    private var observation: NSKeyValueObservation?

    init(report: @escaping (Double) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in report(progress.fractionCompleted) }
    }
}
