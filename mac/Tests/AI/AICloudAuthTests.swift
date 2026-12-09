import Foundation
import XCTest

/// `AICloudAuth`：每种服务商带哪个鉴权头，docs/ai-service/DESIGN.md §4.8。
/// 最要紧的一条：Cloudflare 网关**绝不能**带 `x-api-key` —— 带了网关就改用请求里的 Key，不用存在网关上的那把。
final class AICloudAuthTests: XCTestCase {

    func testAnthropicSendsXAPIKeyOnly() {
        XCTAssertEqual(AICloudAuth.apiKeyHeader.headers(key: "sk-ant-test"), ["x-api-key": "sk-ant-test"])
    }

    func testCloudflareGatewaySendsOnlyTheGatewayHeader() {
        let headers = AICloudAuth.cloudflareGateway.headers(key: "gateway-token")
        XCTAssertEqual(headers, ["cf-aig-authorization": "Bearer gateway-token"])
        XCTAssertNil(headers["x-api-key"])
        XCTAssertNil(headers["Authorization"])
    }

    /// 自定义 Claude 协议：两个头都带同一把 Key（有的接口只认 x-api-key，有的只认 Bearer）。
    func testCustomClaudeSendsBothHeaders() {
        XCTAssertEqual(AICloudAuth.apiKeyAndBearer.headers(key: "k1"), ["x-api-key": "k1", "Authorization": "Bearer k1"])
    }

    func testOpenAICompatibleSendsBearer() {
        XCTAssertEqual(AICloudAuth.bearer.headers(key: "sk-test"), ["Authorization": "Bearer sk-test"])
    }

    /// 指向本机的 OpenAI 兼容服务（Ollama）可以不填 Key：一个鉴权头都不带，也不发空的 `Bearer `。
    func testEmptyKeySendsNoAuthHeader() {
        for auth in [AICloudAuth.apiKeyHeader, .cloudflareGateway, .bearer, .apiKeyAndBearer] {
            XCTAssertEqual(auth.headers(key: ""), [:], "\(auth)")
        }
    }
}
