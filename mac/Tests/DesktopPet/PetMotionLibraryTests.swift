import simd
import XCTest

final class PetMotionLibraryTests: XCTestCase {
    /// 仓库里真正打进 App 的动作包。
    private let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Sources/Resources/PetMotions")

    private func library(_ name: String) throws -> PetMotionLibrary {
        try XCTUnwrap(PetMotionLibrary(data: Data(contentsOf: folder.appendingPathComponent(name + ".bin"))))
    }

    func testEveryActExistsInBothLibraries() throws {
        for name in ["anime", "chibi"] {
            let clips = try library(name).clips
            XCTAssertEqual(PetActs.allClips.subtracting(clips.keys), [], name)
            XCTAssertGreaterThan(try XCTUnwrap(clips["Walk"]?.speed), 0.5)
            XCTAssertGreaterThan(try XCTUnwrap(clips["Run"]?.speed), 1.5)
        }
    }

    func testEveryPropFileExistsAndIsUsed() throws {
        let used = try Set(["anime", "chibi"].flatMap { try library($0).clips.values.flatMap { ($0.props ?? []).map(\.id) } })
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("props").path)
        XCTAssertEqual(used, Set(files.map { ($0 as NSString).deletingPathExtension }))
    }

    func testLoopsCloseAndRotationsAreUnit() throws {
        let library = try library("anime")
        for name in ["Idle", "Walk", "Run", "ReadBook", "StaffSpin"] {
            let clip = try XCTUnwrap(library.clips[name])
            let first = library.rotations(clip, frame: 0), last = library.rotations(clip, frame: clip.frames - 1)
            for (bone, q) in first {
                XCTAssertEqual(q.length, 1, accuracy: 1e-3)
                XCTAssertGreaterThan(abs(simd_dot(q.vector, last[bone]!.vector)), 0.999, "\(name) \(bone)")
            }
            XCTAssertEqual(library.hips(clip, frame: 0).y, library.hips(clip, frame: clip.frames - 1).y, accuracy: 0.005)
            // 越界的帧号收到两端，不崩。
            XCTAssertEqual(library.hips(clip, frame: 9999), library.hips(clip, frame: clip.frames - 1))
        }
    }

    func testDamagedFilesAreRejected() throws {
        let data = try Data(contentsOf: folder.appendingPathComponent("anime.bin"))
        XCTAssertNil(PetMotionLibrary(data: Data()))
        XCTAssertNil(PetMotionLibrary(data: Data("BXMO".utf8)))
        XCTAssertNil(PetMotionLibrary(data: data.dropLast(2000)))
        XCTAssertNil(PetMotionLibrary(data: Data(data.prefix(300))))
        XCTAssertNil(PetMotionLibrary(data: Data("GLTF".utf8) + data.dropFirst(4)))
    }

    func testRepeatedNamesBecomeOneStep() {
        let steps = PetActs.steps(["StaffIdle", "StaffSpin", "StaffSpin", "StaffIdle"])
        XCTAssertEqual(steps.map(\.name), ["StaffIdle", "StaffSpin", "StaffIdle"])
        XCTAssertEqual(steps.map(\.times), [1, 2, 1])
        XCTAssertTrue(PetActs.steps([]).isEmpty)
    }

    func testDrinkReminderUsesTheCupOnlyWhenAvailable() {
        let old = ["sit_down", "sit_hold_drink", "stand_up"]
        XCTAssertEqual(PetActs.modern(old) { _ in true }, ["DrinkCup"])
        XCTAssertEqual(PetActs.modern(old) { _ in false }, old)
        XCTAssertEqual(PetActs.modern(["stretch"]) { _ in true }, ["stretch"])
    }
}
