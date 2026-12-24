import XCTest

final class PetLibraryTests: XCTestCase {
    private func parse(_ text: String) -> PetLibrary.Reference? { try? PetLibrary.parse(text) }

    private func failure<T>(_ body: @autoclosure () throws -> T) -> PetLibrary.Failure? {
        do { _ = try body(); return nil } catch { return error as? PetLibrary.Failure }
    }

    // MARK: - 路径 / 链接

    func testRepositoryPaths() {
        let alpaca = PetLibrary.Reference.path("game/creatures/alpaca")
        XCTAssertEqual(parse("game/creatures/alpaca"), alpaca)
        XCTAssertEqual(parse("  /game/creatures/alpaca/ \n"), alpaca)
        XCTAssertEqual(parse("./game/creatures/alpaca"), alpaca)
        XCTAssertEqual(parse("\"game/creatures/alpaca\""), alpaca)
        XCTAssertEqual(parse("3d-resources/game/creatures/alpaca"), alpaca)
        // 本机克隆里的路径（从终端 / 访达拷贝的）
        XCTAssertEqual(parse("/Users/me/3d-resources/game/creatures/alpaca"), alpaca)
        XCTAssertEqual(parse("file:///Users/me/3d-resources/game/creatures/alpaca/"), alpaca)
        XCTAssertEqual(parse("alpaca"), .id("alpaca"))
    }

    /// 设置里「生物」「角色」打开的网页：点进一个文件夹以后地址栏里的网址就能装。
    func testFolderPagesOpenedFromSettings() {
        XCTAssertEqual(parse(PetLibrary.creaturesURL.absoluteString + "/alpaca"), .path("game/creatures/alpaca"))
        XCTAssertEqual(parse(PetLibrary.charactersURL.absoluteString + "/ache"), .path("game/characters/ache"))
    }

    func testLinks() {
        let alpaca = PetLibrary.Reference.path("game/creatures/alpaca")
        let file = PetLibrary.Reference.path("game/characters/ache/model/ChibiAChe.vrm")
        XCTAssertEqual(parse("https://github.com/qiaob/3d-resources/tree/main/game/creatures/alpaca"), alpaca)
        XCTAssertEqual(parse("github.com/qiaob/3d-resources/tree/main/game/creatures/alpaca?tab=readme#x"), alpaca)
        XCTAssertEqual(parse("https://github.com/qiaob/3d-resources/blob/main/game/characters/ache/model/ChibiAChe.vrm"), file)
        XCTAssertEqual(parse("https://raw.githubusercontent.com/qiaob/3d-resources/main/game/characters/ache/model/ChibiAChe.vrm"), file)
        XCTAssertEqual(parse("https://raw.githubusercontent.com/qiaob/3d-resources/refs/heads/main/game/characters/ache/model/ChibiAChe.vrm"), file)
        XCTAssertEqual(parse("https://cdn.jsdelivr.net/gh/qiaob/3d-resources@main/game/characters/ache/model/ChibiAChe.vrm"), file)
        XCTAssertEqual(parse("https://qiaob.github.io/3d-resources/#alpaca"), .id("alpaca"))
        XCTAssertEqual(parse("https://qiaob.github.io/3d-resources/characters.html#xiaoyu/base/Idle"), .id("xiaoyu"))
        XCTAssertEqual(parse("https://qiaob.github.io/3d-resources/game/creatures/alpaca/model/Alpaca.glb"),
                       .path("game/creatures/alpaca/model/Alpaca.glb"))
    }

    func testOtherSourcesAreRefused() {
        for text in ["https://github.com/someone/3d-resources/tree/main/game/creatures/alpaca",
                     "https://github.com/qiaob/baobox_mac/tree/main/assets/pets/fox",
                     "https://example.com/3d-resources/game/creatures/alpaca",
                     "https://cdn.jsdelivr.net/gh/qiaob/3d-resources-fork@main/a/b",
                     "http://"] {
            XCTAssertEqual(failure(try PetLibrary.parse(text)), .otherSource, text)
        }
        for text in ["", "  / ", "https://github.com/qiaob/3d-resources", "https://qiaob.github.io/3d-resources/"] {
            XCTAssertEqual(failure(try PetLibrary.parse(text)), .notFound, text)
        }
    }

    // MARK: - 清单

    private let catalog = """
    [
      {"id":"alpaca","name":"羊驼","dir":"game/creatures/alpaca","file":"game/creatures/alpaca/model/Alpaca.glb","size":663680,
       "animations":["idle","walk","run"],"animation":"idle","files":[{"path":"game/creatures/alpaca/model/Alpaca.glb","size":663680}]},
      {"id":"alpaca-hat","name":"帽子","dir":"game/props/alpaca-hat","file":"game/props/alpaca-hat/model/Hat.glb","size":10},
      {"id":"broken","name":7},
      {"id":"human-combat","name":"战斗动作","dir":"game/animations/human-combat","file":"game/animations/human-combat/model/HumanCombat.glb",
       "animations":["SwordIdle"],"animation":"SwordIdle"},
      {"id":"../up","name":"坏编号","dir":"game/creatures/up","file":"game/creatures/up/model/Up.glb","animations":["idle"]},
      {"id":"ache-anime","name":"阿澈 动漫","dir":"game/characters/ache","file":"game/characters/ache/model/AnimeAChe.glb","size":1,
       "files":[{"path":"game/characters/ache/model/AnimeAChe.vrm","size":2515640},{"path":"game/characters/ache/model/ChibiAChe.vrm","size":2524408}]},
      {"id":"ache-chibi","name":"阿澈 Q版","dir":"game/characters/ache","file":"game/characters/ache/model/ChibiAChe.glb","size":2,
       "files":[{"path":"game/characters/ache/model/AnimeAChe.vrm","size":2515640},{"path":"game/characters/ache/model/ChibiAChe.vrm","size":2524408}]}
    ]
    """

    private func models(_ text: String) throws -> [PetLibrary.Model] {
        try PetLibrary.models(for: PetLibrary.parse(text), in: PetLibrary.decodeCatalog(Data(catalog.utf8)))
    }

    func testFindsCreature() throws {
        let expected = PetLibrary.Model(id: "alpaca", name: "羊驼", file: "game/creatures/alpaca/model/Alpaca.glb", size: 663680,
                                        idle: "idle", walk: "walk")
        for text in ["game/creatures/alpaca", "Game/Creatures/Alpaca", "game/creatures/alpaca/model/Alpaca.fbx",
                     "game/creatures/alpaca/preview/actions.jpg", "https://qiaob.github.io/3d-resources/#alpaca"] {
            XCTAssertEqual(try models(text), [expected], text)
        }
        XCTAssertEqual(expected.folder, "3dr-alpaca")
        XCTAssertEqual(expected.localFile, "model.glb")
    }

    func testCharactersUseVRMAndMayNeedAChoice() throws {
        let both = try models("game/characters/ache")
        XCTAssertEqual(both.map(\.name), ["阿澈 动漫", "阿澈 Q版"])
        XCTAssertEqual(both.map(\.file), ["game/characters/ache/model/AnimeAChe.vrm", "game/characters/ache/model/ChibiAChe.vrm"])
        XCTAssertEqual(both.map(\.size), [2515640, 2524408])
        XCTAssertEqual(both[0].localFile, "model.vrm")
        XCTAssertEqual(try models("https://qiaob.github.io/3d-resources/characters.html#ache/base/Idle"), both)
        XCTAssertEqual(try models("game/characters/ache/model/ChibiAChe.vrm").map(\.id), ["ache-chibi"])
        XCTAssertEqual(try models("game/characters/ache/model/AnimeAChe.glb").map(\.id), ["ache-anime"])
        XCTAssertEqual(try models("https://qiaob.github.io/3d-resources/#ache-chibi").map(\.id), ["ache-chibi"])
    }

    func testNotFoundAndNotAnimated() {
        XCTAssertEqual(failure(try models("game/props/alpaca-hat")), .notAnimated)
        XCTAssertEqual(failure(try models("game/animations/human-combat")), .notAnimated, "动作库不是角色")
        XCTAssertEqual(failure(try models("game/creatures/alpac")), .notFound)
        XCTAssertEqual(failure(try models("game/creatures")), .notFound)
        XCTAssertEqual(failure(try models("broken")), .notFound)
        // 编号里有斜杠 / 点的不能拿来当文件夹名
        XCTAssertNotNil(failure(try models("game/creatures/up")))
    }

    // MARK: - 动作

    func testClipChoice() {
        func check(_ animations: [String], _ preferred: String?, _ idle: String?, _ walk: String?, line: UInt = #line) {
            let clips = PetLibrary.clips(animations: animations, preferred: preferred)
            XCTAssertEqual(clips.idle, idle, line: line)
            XCTAssertEqual(clips.walk, walk, line: line)
        }
        check(["attack", "idle", "run", "walk"], "attack", "idle", "walk")
        check(["fly", "fly_forward", "sleep", "attack", "death"], "fly", "fly", "fly_forward")
        check(["swim", "swim_fast", "idle", "attack"], "idle", "idle", "swim")
        check(["idle", "crawl", "hide"], "idle", "idle", "crawl")
        check(["idle", "slither", "attack"], "idle", "idle", "slither")
        check(["Idle", "Walk", "Wave"], nil, "Idle", "Walk")
        // 食人花：挪不了，走路时照样待机
        check(["idle", "attack", "hit", "death"], "idle", "idle", "idle")
        // 没有待机也没指定：别拿攻击当待机
        check(["attack", "fly"], nil, "fly", "fly")
    }

    func testManifestAndInstalledList() throws {
        let pets = FileManager.default.temporaryDirectory.appendingPathComponent("pets-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: pets) }
        let alpaca = try XCTUnwrap(try models("alpaca").first), ache = try XCTUnwrap(try models("ache-chibi").first)
        for model in [alpaca, ache] {
            let dir = pets.appendingPathComponent(model.folder)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try PetLibrary.manifest(for: model).write(to: dir.appendingPathComponent("pet.json"))
            try Data(count: 5).write(to: dir.appendingPathComponent(model.localFile))
        }
        // 自制形象、没下完的暂存目录都不算
        for name in ["mine", ".download-3dr-x", "3dr-empty"] {
            try FileManager.default.createDirectory(at: pets.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        XCTAssertEqual(PetLibrary.installed(in: pets), [.init(id: "3dr-ache-chibi", name: "阿澈 Q版", size: 5),
                                                        .init(id: "3dr-alpaca", name: "羊驼", size: 5)])
        let json = try JSONSerialization.jsonObject(with: PetLibrary.manifest(for: alpaca)) as? [String: Any]
        XCTAssertEqual(json?["clips"] as? [String: String], ["idle": "idle", "walk": "walk"])
        // VRM 不能写 clips：写了就不用 App 生成的那套动作了
        XCTAssertNil((try JSONSerialization.jsonObject(with: PetLibrary.manifest(for: ache)) as? [String: Any])?["clips"])
        XCTAssertEqual(PetLibrary.installed(in: pets.appendingPathComponent("none")), [])
    }

    func testCompleteGLB() {
        var data = Data("glTF".utf8) + Data([2, 0, 0, 0, 24, 0, 0, 0]) + Data(count: 12)
        XCTAssertTrue(PetLibrary.isCompleteGLB(data))
        XCTAssertTrue(PetLibrary.isCompleteGLB((Data(count: 3) + data).dropFirst(3)))
        XCTAssertFalse(PetLibrary.isCompleteGLB(data.dropLast()))
        data[0] = 0
        XCTAssertFalse(PetLibrary.isCompleteGLB(data))
        XCTAssertFalse(PetLibrary.isCompleteGLB(Data("<html>404</html>".utf8)))
    }
}
