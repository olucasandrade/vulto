import XCTest
@testable import VultoSecrets

final class SecretTests: XCTestCase {
    func testMemoryStore() throws {
        let store = InMemorySecretStore()
        XCTAssertNil(try store.load(account: KeychainAccount.openRouter))
        try store.save(account: KeychainAccount.openRouter, secret: "sk-test-value")
        XCTAssertEqual(try store.load(account: KeychainAccount.openRouter), "sk-test-value")
        try store.delete(account: KeychainAccount.openRouter)
        XCTAssertNil(try store.load(account: KeychainAccount.openRouter))
    }

    func testRedactsAssignmentsTokensAndLiterals() {
        let redactor = SecretRedactor(extraLiterals: ["super-secret-value"])
        let input = """
        API_KEY=abcd1234 export TOKEN=zzzzzzzz
        curl -H "Authorization: Bearer abcdefghijklmnop" https://example.test
        sk-abcdefghijklmnopqrst
        ghp_abcdefghijklmnopqrst
        AKIAIOSFODNN7EXAMPLE
        keep super-secret-value out
        hello world
        """
        let output = redactor.redact(input)
        XCTAssertFalse(output.contains("abcd1234"))
        XCTAssertFalse(output.contains("zzzzzzzz"))
        XCTAssertFalse(output.contains("abcdefghijklmnop"))
        XCTAssertFalse(output.contains("sk-abcdefghijklmnopqrst"))
        XCTAssertFalse(output.contains("ghp_abcdefghijklmnopqrst"))
        XCTAssertFalse(output.contains("AKIAIOSFODNN7EXAMPLE"))
        XCTAssertFalse(output.contains("super-secret-value"))
        XCTAssertTrue(output.contains("hello world"))
        XCTAssertTrue(output.contains("[REDACTED]"))
    }

    func testShortLiteralIsKept() {
        let redactor = SecretRedactor(extraLiterals: ["short"])
        XCTAssertEqual(redactor.redact("short story"), "short story")
    }

    func testExplicitExportIsAvailableForOutputRedaction() {
        let command = #"export FOO="a private string" && echo "$FOO""#
        let literals = SecretRedactor.exportedLiterals(in: command)
        XCTAssertEqual(literals, ["a private string"])
        XCTAssertEqual(SecretRedactor(extraLiterals: literals).redact("echoed a private string"), "echoed [REDACTED]")
    }

}
