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

    /// Cloudflare REST API：令牌放 Authorization，网关名放 cf-aig-gateway-id；同样不带 x-api-key。
    func testCloudflareRESTSendsBearerAndGatewayID() {
        let headers = AICloudAuth.cloudflareREST(gateway: "main").headers(key: "cf-token")
        XCTAssertEqual(headers, ["Authorization": "Bearer cf-token", "cf-aig-gateway-id": "main"])
        XCTAssertNil(headers["x-api-key"])
        XCTAssertNil(headers["cf-aig-authorization"])
    }

    /// 网关名空（或全是空白）就不带这个头，走账户的 default 网关；前后空白去掉；Key 空一个头都不带。
    func testCloudflareRESTGatewayEdgeCases() {
        XCTAssertEqual(AICloudAuth.cloudflareREST(gateway: "").headers(key: "t"), ["Authorization": "Bearer t"])
        XCTAssertEqual(AICloudAuth.cloudflareREST(gateway: "  ").headers(key: "t"), ["Authorization": "Bearer t"])
        XCTAssertEqual(AICloudAuth.cloudflareREST(gateway: " main\n").headers(key: "t"),
                       ["Authorization": "Bearer t", "cf-aig-gateway-id": "main"])
        XCTAssertEqual(AICloudAuth.cloudflareREST(gateway: "main").headers(key: ""), [:])
        XCTAssertEqual(AICloudAuth.cloudflareREST(gateway: "main").headers(key: "Bearer t"),
                       ["Authorization": "Bearer t", "cf-aig-gateway-id": "main"])
    }

    /// 自定义 Claude 协议：两个头都带同一把 Key（有的接口只认 x-api-key，有的只认 Bearer）。
    func testCustomClaudeSendsBothHeaders() {
        XCTAssertEqual(AICloudAuth.apiKeyAndBearer.headers(key: "k1"), ["x-api-key": "k1", "Authorization": "Bearer k1"])
    }

    /// 连「Bearer 」一起粘贴的令牌不会变成 `Bearer Bearer …`。
    func testPastedBearerPrefixIsStripped() {
        XCTAssertEqual(AICloudAuth.cloudflareGateway.headers(key: "Bearer tok"), ["cf-aig-authorization": "Bearer tok"])
        XCTAssertEqual(AICloudAuth.cloudflareGateway.headers(key: "  bearer  tok \n"), ["cf-aig-authorization": "Bearer tok"])
        XCTAssertEqual(AICloudAuth.bearer.headers(key: "BEARER sk-1"), ["Authorization": "Bearer sk-1"])
        XCTAssertEqual(AICloudAuth.apiKeyHeader.headers(key: "Bearer"), ["x-api-key": "Bearer"]) // 没有空格就不是前缀
        XCTAssertEqual(AICloudAuth.bearer.headers(key: "Bearer "), [:])
        XCTAssertEqual(AICloudAuth.bearer.headers(key: "bearertoken"), ["Authorization": "Bearer bearertoken"])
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
