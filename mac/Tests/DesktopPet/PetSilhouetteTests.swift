import XCTest
import simd

final class PetSilhouetteTests: XCTestCase {
    /// 左下角四分之一窗口的一个方块。
    private func square() -> PetSilhouette.Mask {
        var mask = PetSilhouette.empty
        PetSilhouette.draw(points: [SIMD2(0, 0), SIMD2(0.5, 0), SIMD2(0.5, 0.5), SIMD2(0, 0.5)], triangles: [0, 1, 2, 0, 2, 3], into: &mask)
        return mask
    }

    func testOnlyTheBodyIsHit() {
        var shape = PetSilhouette(key: "k")
        shape.masks["idle"] = PetSilhouette.yaws.map { _ in square() }
        func hit(_ x: Double, _ y: Double) -> Bool? { shape.contains(x: x, y: y, clip: "idle", yaw: 0) }
        XCTAssertEqual(hit(0.25, 0.25), true)
        XCTAssertEqual(hit(0, 0), true)
        XCTAssertEqual(hit(0.52, 0.25), true)     // 旁边多认一格
        XCTAssertEqual(hit(0.6, 0.25), false)
        XCTAssertEqual(hit(0.25, 0.6), false)
        XCTAssertEqual(hit(1, 1), false)
        XCTAssertEqual(hit(-0.1, 0.2), false)
        XCTAssertNil(shape.contains(x: 0.2, y: 0.2, clip: "walk", yaw: 0))
        XCTAssertNil(shape.contains(x: 0.2, y: 0.2, clip: "idle", yaw: .nan))
    }

    func testUsesTheNearestFacing() {
        var shape = PetSilhouette(key: "k")
        shape.masks["walk"] = PetSilhouette.yaws.map { $0 > 1 ? square() : PetSilhouette.empty }
        XCTAssertEqual(shape.contains(x: 0.2, y: 0.2, clip: "walk", yaw: .pi / 2), true)
        XCTAssertEqual(shape.contains(x: 0.2, y: 0.2, clip: "walk", yaw: -.pi / 2), false)
    }

    func testBrokenOrOffscreenTrianglesDrawNothing() {
        var mask = PetSilhouette.empty
        PetSilhouette.draw(points: [SIMD2(.nan, 0), SIMD2(.infinity, 1), SIMD2(0, .infinity), SIMD2(2, 2), SIMD2(3, 2), SIMD2(3, 3)],
                           triangles: [0, 1, 2, 3, 4, 5, 0, 3], into: &mask)
        XCTAssertEqual(mask, PetSilhouette.empty)
    }

    func testSurvivesSaving() throws {
        var shape = PetSilhouette(key: "k")
        shape.masks["idle"] = PetSilhouette.yaws.map { _ in square() }
        XCTAssertEqual(try PropertyListDecoder().decode(PetSilhouette.self, from: PropertyListEncoder().encode(shape)), shape)
    }
}
