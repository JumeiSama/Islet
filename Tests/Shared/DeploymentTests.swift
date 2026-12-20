import Foundation
import XCTest
import IsletShared

final class DeploymentTests: XCTestCase {
    private var rule: AddonDeployment {
        AddonDeployment(id:UUID(), targets:[UUID()], minimum:"1.10", identifier:"addon", pending:[])
    }
    private func row(_ version:String) -> LocalAddon {
        LocalAddon(name:"示例",version:version,state:"停用",identifier:"addon")
    }
    func testMultipleCopiesAndIdentity() {
        var other = row("8")
        other.identifier = "another"
        XCTAssertEqual(rule.assess([other]),.missing)
        XCTAssertTrue(rule.assess([row("1.9"),other]).needsReview)
        XCTAssertEqual(rule.assess([row("1.9"),row("1.10.0")]),.meets(row("1.10.0")))
        XCTAssertFalse(rule.assess([row("1.10")]).needsReview)
        XCTAssertTrue(rule.status([row("1.10")]).contains("停用"))
        XCTAssertEqual(rule.assess([row("1.9"),row("1.10rc1")]),.unknown)
    }
    func testHistoryAndPersistence() throws {
        var previous = rule
        previous.previousMinimums = ["1.9","1.10","1.8","1.9",""] + (1...16).map { "0.\($0)" }
        let decoded = try JSONDecoder().decode(AddonDeployment.self,from:JSONEncoder().encode(previous))
        XCTAssertEqual(decoded.targets,previous.targets)
        let history = decoded.history(changingTo:"1.9")
        XCTAssertEqual(history.count,10)
        XCTAssertEqual(Array(history.prefix(2)),["1.10","1.8"])
        XCTAssertFalse(history.contains("1.9"))
    }
}
