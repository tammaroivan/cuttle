import CuttleCore
import XCTest

final class FieldDetectorTests: XCTestCase {
    private func masked(_ text: String, fieldMasking: Bool = true) -> String {
        let masker = Masker { MaskOptions(detector: DetectorConfig(fieldMasking: fieldMasking)) }
        return masker.mask(text).text
    }

    // MARK: Key tokenisation and classification

    func testTokens() {
        XCTAssertEqual(FieldDetector.tokens("customerEmail"), ["customer", "email"])
        XCTAssertEqual(FieldDetector.tokens("CUSTOMER_EMAIL"), ["customer", "email"])
        XCTAssertEqual(FieldDetector.tokens("X-Customer-Email"), ["x", "customer", "email"])
        XCTAssertEqual(FieldDetector.tokens("HTTPAuthHeader"), ["http", "auth", "header"])
        XCTAssertEqual(FieldDetector.tokens("address_line1"), ["address", "line1"])
    }

    func testClassify() {
        XCTAssertEqual(FieldDetector.classify(key: "customer_email"), .kind(.email))
        XCTAssertEqual(FieldDetector.classify(key: "firstName"), .kind(.name))
        XCTAssertEqual(FieldDetector.classify(key: "name"), .ambiguousName)
        XCTAssertEqual(FieldDetector.classify(key: "user"), .userOrName)
        XCTAssertEqual(FieldDetector.classify(key: "user_id"), .kind(.user))
        XCTAssertEqual(FieldDetector.classify(key: "STRIPE_SECRET_KEY"), .kind(.secret))
        XCTAssertEqual(FieldDetector.classify(key: "postal_code"), .kind(.address))
        XCTAssertEqual(FieldDetector.classify(key: "dateOfBirth"), .kind(.dob))
        XCTAssertEqual(FieldDetector.classify(key: "X-Forwarded-For"), .kind(.ip))
        // Metadata about a value, not the value.
        XCTAssertNil(FieldDetector.classify(key: "token_type"))
        XCTAssertNil(FieldDetector.classify(key: "max_tokens"))
        XCTAssertNil(FieldDetector.classify(key: "email_verified"))
        XCTAssertNil(FieldDetector.classify(key: "user_agent"))
        XCTAssertNil(FieldDetector.classify(key: "service_name"))
        XCTAssertNil(FieldDetector.classify(key: "mac_address"))
    }

    func testPersonNameHeuristic() {
        XCTAssertTrue(FieldDetector.looksLikePersonName("daniel o'brien"))
        XCTAssertTrue(FieldDetector.looksLikePersonName("Sarah"))
        XCTAssertFalse(FieldDetector.looksLikePersonName("checkout-service"))
        XCTAssertFalse(FieldDetector.looksLikePersonName("PRODUCTION"))
        XCTAssertFalse(FieldDetector.looksLikePersonName("str"))
        XCTAssertFalse(FieldDetector.looksLikePersonName("Standard plan"))
    }

    // MARK: The headline case

    func testFileAndFolderNamesAreNotNames() {
        let out = masked("""
        	new file:   Benchmarks/corpus/01-json-api.txt
        	new file:   Sources/Cuttle/Keystrokes.swift
        Sarah Mitchell edited Sources/App/Main.swift yesterday.
        """)
        XCTAssertTrue(out.contains("Benchmarks/corpus"), out)
        XCTAssertTrue(out.contains("Keystrokes.swift"), out)
        XCTAssertTrue(out.contains("Main.swift"), out)
        XCTAssertFalse(out.contains("Sarah Mitchell"), out)
    }

    func testLowercaseNameInJSONIsMaskedByKey() {
        let input = #"{"name": "daniel o'brien", "customer_email": "dobrien@example.com", "service": "checkout"}"#
        XCTAssertEqual(masked(input), #"{"name": "[NAME_1]", "customer_email": "[EMAIL_1]", "service": "checkout"}"#)
        // Without field masking the lowercase name gets through.
        XCTAssertTrue(masked(input, fieldMasking: false).contains("daniel o'brien"))
    }

    func testNameFoundInAFieldIsMaskedEverywhere() {
        let input = """
        {"first_name": "daniel"}
        charge failed for daniel
        """
        XCTAssertEqual(masked(input), "{\"first_name\": \"[NAME_1]\"}\ncharge failed for [NAME_1]")
    }

    func testParentObjectGivesContext() {
        XCTAssertEqual(masked(#"{"customer": {"id": 48213, "name": "li"}}"#), #"{"customer": {"id": [USER_1], "name": "[NAME_1]"}}"#)
        XCTAssertEqual(masked(#"{"items": [{"name": "Standard plan"}]}"#), #"{"items": [{"name": "Standard plan"}]}"#)
        XCTAssertEqual(masked("User(id=48213, name=\"mei chen\")"), "User(id=[USER_1], name=\"[NAME_1]\")")
    }

    func testEscapedJSONInsideALogLine() {
        let input = #"{"msg":"req","body":"{\"email\":\"a@example.com\",\"password\":\"hunter2\"}"}"#
        XCTAssertEqual(masked(input), #"{"msg":"req","body":"{\"email\":\"[EMAIL_1]\",\"password\":\"[SECRET_1]\"}"}"#)
    }

    // MARK: Developer formats

    func testConnectionString() {
        XCTAssertEqual(masked("postgres://dobrien:s3cr3t@db.example.com:5432/app"),
                       "postgres://[USER_1]:[SECRET_1]@db.example.com:5432/app")
        XCTAssertEqual(masked("redis://:pw123456@cache:6379"), "redis://:[SECRET_1]@cache:6379")
        // Service accounts aren't personal.
        XCTAssertEqual(masked("postgres://postgres:pw@localhost/db"), "postgres://postgres:[SECRET_1]@localhost/db")
    }

    func testAuthorizationKeepsScheme() {
        XCTAssertEqual(masked("Authorization: Bearer abc.def.ghi"), "Authorization: Bearer [SECRET_1]")
        XCTAssertEqual(masked(#"-H "Authorization: Basic ZG9iOnB3""#), #"-H "Authorization: Basic [SECRET_1]""#)
    }

    func testDotEnv() {
        let input = """
        NODE_ENV=development
        DB_PASSWORD=hunter2
        ADMIN_EMAIL=ops@example.com
        """
        XCTAssertEqual(masked(input), "NODE_ENV=development\nDB_PASSWORD=[SECRET_1]\nADMIN_EMAIL=[EMAIL_1]")
    }

    func testLogfmtAndHomeDirectory() {
        XCTAssertEqual(masked(#"level=error user_id=4821 msg="declined""#), #"level=error user_id=[USER_1] msg="declined""#)
        XCTAssertEqual(masked(#"File "/Users/dobrien/app/x.py", line 3"#), #"File "/Users/[USER_1]/app/x.py", line 3"#)
        XCTAssertEqual(masked("/home/runner/work/app"), "/home/runner/work/app")
    }

    func testKubernetesNamesAreLeftAlone() {
        let input = """
        metadata:
          name: checkout-service
        env:
          - name: DB_PASSWORD
            value: hunter2
        """
        let out = masked(input)
        XCTAssertTrue(out.contains("name: checkout-service"))
        XCTAssertTrue(out.contains("value: [SECRET_1]"))
    }

    func testPlaceholdersAreNotMasked() {
        XCTAssertEqual(masked(#"{"password": "[FILTERED]", "token": null, "api_key": "${API_KEY}"}"#),
                       #"{"password": "[FILTERED]", "token": null, "api_key": "${API_KEY}"}"#)
    }

    // MARK: Vault

    func testUnmaskRoundTripAndHTMLEscaping() {
        let masker = Masker { MaskOptions() }
        let out = masker.mask(#"{"name": "daniel o'brien"}"#).text
        XCTAssertEqual(masker.vault.unmask(out).text, #"{"name": "daniel o'brien"}"#)
        XCTAssertTrue(masker.vault.containsKnownToken("Hi [NAME_1]"))
        XCTAssertFalse(masker.vault.containsKnownToken("Hi [NAME_9]"))
        let html = masker.vault.unmask("<p>[NAME_1]</p>", escape: { $0.replacingOccurrences(of: "'", with: "&#39;") })
        XCTAssertEqual(html.text, "<p>daniel o&#39;brien</p>")
        XCTAssertEqual(html.replaced, 1)
    }

    func testSummary() {
        let masker = Masker { MaskOptions() }
        let r = masker.mask(#"{"first_name": "ana", "last_name": "lima", "email": "ana@example.com"}"#)
        XCTAssertEqual(r.summary, "2 NAME, 1 EMAIL")
    }
}
