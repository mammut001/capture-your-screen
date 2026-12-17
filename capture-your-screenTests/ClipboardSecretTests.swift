import XCTest
import AppKit
@testable import capture_your_screen

// Sample credentials are assembled from pieces so secret scanners don't flag this file.
private enum Fake {
    static let anthropic = "sk-" + "ant-api03-" + "ExampleOnlyNotARealKey7f3a"
    static let openAI = "sk-" + "proj-" + "ExampleOnly0NotARealKey9x2Q"
    static let github = "gh" + "p_" + String(repeating: "Ab1", count: 12)
    static let githubPAT = "github" + "_pat_" + String(repeating: "Ab1", count: 14)
    static let aws = "AK" + "IA" + "EXAMPLEEXAMPLE12"
    static let google = "AI" + "za" + String(repeating: "Ab1", count: 11) + "xy"
    static let slack = "xo" + "xb-" + "0000000000-example"
    static let stripe = "sk_" + "live_" + String(repeating: "Ab1", count: 8)
    static let jwt = "ey" + "JhbGciOiJIUzI1NiJ9." + "ey" + "JzdWIiOiJleGFtcGxlIn0." + "c2lnbmF0dXJlZXhhbXBsZQ"
    static let privateKey = "-----BEGIN " + "PRIVATE KEY-----\nMIIexamplebody\nmorebody\n-----END " + "PRIVATE KEY-----"
}

final class ClipboardSecretDetectorTests: XCTestCase {
    private func label(_ text: String) -> String? { ClipboardSecretDetector.detect(in: text)?.label }

    func testKnownFormats() {
        XCTAssertEqual(label(Fake.anthropic), "Anthropic API key")
        XCTAssertEqual(label(Fake.openAI), "API key")
        XCTAssertEqual(label(Fake.github), "GitHub token")
        XCTAssertEqual(label(Fake.githubPAT), "GitHub token")
        XCTAssertEqual(label(Fake.aws), "AWS access key")
        XCTAssertEqual(label(Fake.google), "Google API key")
        XCTAssertEqual(label(Fake.slack), "Slack token")
        XCTAssertEqual(label(Fake.stripe), "Stripe key")
        XCTAssertEqual(label(Fake.jwt), "Access token (JWT)")
        XCTAssertEqual(label(Fake.privateKey), "Private key")
    }

    func testAssignmentsHeadersAndLinks() {
        XCTAssertEqual(label("DATABASE_PASSWORD=correcthorse"), "Secret value")
        XCTAssertEqual(label("export MY_SERVICE_TOKEN=\"abcdefgh12345\""), "Secret value")
        XCTAssertEqual(label("API_KEY: abcdefgh12345"), "Secret value")
        XCTAssertEqual(label("Authorization: Bearer abc123def456ghi789jkl"), "Bearer token")
        XCTAssertEqual(label("https://example.com/cb?access_token=abcdef1234567890xyz"), "Token in a link")
    }

    func testOrdinaryTextIsLeftAlone() {
        let ordinary = [
            "hello world",
            "128 Maple Street, Unit 4B",
            "git rebase --onto main feature~3 feature",
            "https://github.com/sparkle-project/Sparkle/releases",
            "https://example.com/search?q=token",
            "task-runner-configuration-for-the-build-system",
            "sk-learn-is-a-library-with-a-long-hyphenated-name",
            "MONKEY=bananabanana",
            "API_KEY=$OPENAI_KEY",
            "API_KEY=<your-key-here>",
            "The bearer of this letter is authorized",
            "周六下午三点带猫去打疫苗，记得带本子",
            "Keep the token somewhere safe.",
            "245d612f445a469776759203 88fe3734a09",
        ]
        for text in ordinary {
            XCTAssertNil(ClipboardSecretDetector.detect(in: text), text)
        }
    }

    func testMaskingKeepsOnlyPrefixAndLastFour() {
        let finding = ClipboardSecretDetector.detect(in: "ANTHROPIC_API_KEY=" + Fake.anthropic)
        XCTAssertEqual(finding?.masked, "ANTHROPIC_API_KEY=sk-ant-••••••7f3a")
    }

    func testShortValuesShowNothing() {
        XCTAssertEqual(ClipboardSecretDetector.detect(in: "DB_PASSWORD=hunter2hunter")?.masked, "DB_PASSWORD=••••••")
    }

    func testEverySecretInAFileIsMasked() throws {
        let env = """
        PORT=3000
        OPENAI_API_KEY=\(Fake.openAI)
        GITHUB_TOKEN=\(Fake.github)
        AWS_ID=\(Fake.aws)
        NAME=demo
        """
        let masked = try XCTUnwrap(ClipboardSecretDetector.detect(in: env)).masked
        for secret in [Fake.openAI, Fake.github, Fake.aws] {
            XCTAssertFalse(masked.contains(secret))
        }
        XCTAssertTrue(masked.contains("PORT=3000"))
        XCTAssertTrue(masked.contains("NAME=demo"))
    }

    func testPrivateKeyBodyIsMasked() throws {
        let masked = try XCTUnwrap(ClipboardSecretDetector.detect(in: Fake.privateKey)).masked
        XCTAssertFalse(masked.contains("MIIexamplebody"))
        XCTAssertFalse(masked.contains("morebody"))
    }

    func testTruncatedPrivateKeyIsMasked() throws {
        let cut = "-----BEGIN " + "RSA PRIVATE KEY-----\nMIIexamplebody"
        let masked = try XCTUnwrap(ClipboardSecretDetector.detect(in: cut)).masked
        XCTAssertFalse(masked.contains("MIIexamplebody"))
    }
}

@MainActor
final class ClipboardSecretStoreTests: XCTestCase {
    private var pasteboard: NSPasteboard!
    private var dir: URL!
    private var suite: String!
    private var defaults: UserDefaults!
    private var store: ClipboardHistoryStore!
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    private var frontmost: (name: String?, bundleID: String?) = ("Terminal", "com.apple.Terminal")

    override func setUp() async throws {
        pasteboard = NSPasteboard.withUniqueName()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        suite = UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
        defaults.set(true, forKey: ClipboardHistoryStore.enabledKey)
        store = makeStore()
    }

    override func tearDown() async throws {
        store.isEnabled = false
        pasteboard.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeStore() -> ClipboardHistoryStore {
        ClipboardHistoryStore(pasteboard: pasteboard, directory: dir, defaults: defaults,
                              now: { [unowned self] in self.date },
                              frontmostApp: { [unowned self] in self.frontmost })
    }

    private func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        store.poll()
    }

    private func indexText() -> String {
        (try? String(contentsOf: dir.appendingPathComponent("index.json"), encoding: .utf8)) ?? ""
    }

    // MARK: Disk

    func testSecretNeverReachesDisk() {
        copy(Fake.anthropic)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertFalse(indexText().contains(Fake.anthropic))
        // Later saves, triggered by unrelated entries, must not include it either.
        copy("ordinary")
        store.togglePin(store.items[0])
        XCTAssertTrue(indexText().contains("ordinary"))
        XCTAssertFalse(indexText().contains(Fake.anthropic))
    }

    func testSecretIsGoneAfterRelaunch() {
        copy(Fake.github)
        store.isEnabled = false
        defaults.set(true, forKey: ClipboardHistoryStore.enabledKey)
        store = makeStore()
        XCTAssertTrue(store.items.isEmpty)
    }

    func testSecretExpiresAfterTenMinutes() {
        copy(Fake.github)
        date += ClipboardHistoryStore.secretLifetime - 1
        store.purgeExpired()
        XCTAssertEqual(store.items.count, 1)
        date += 1
        XCTAssertTrue(store.filtered(matching: "").isEmpty, "an expired entry must not be listed before the timer fires")
        store.purgeExpired()
        XCTAssertTrue(store.items.isEmpty)
    }

    func testCopyingFromHistoryDoesNotExtendLifetime() {
        copy(Fake.github)
        date += 300
        store.copy(store.items[0])
        date += 301
        store.purgeExpired()
        XCTAssertTrue(store.items.isEmpty)
    }

    func testSecretBeyondTruncationPointIsStillMemoryOnly() {
        copy(String(repeating: "a ", count: ClipboardHistoryStore.maxTextLength) + Fake.github)
        XCTAssertEqual(store.items.first?.isMemoryOnly, true)
    }

    func testProtectionOffStoresNormally() {
        store.hidesSecrets = false
        copy(Fake.github)
        XCTAssertTrue(indexText().contains(Fake.github))
        XCTAssertFalse(store.isMasked(store.items[0]))
    }

    // MARK: User decisions

    func testKeepSavesAndStaysMasked() {
        copy(Fake.github)
        store.keep(store.items[0])
        XCTAssertTrue(indexText().contains(Fake.github))
        XCTAssertTrue(store.isMasked(store.items[0]))
        date += 3600
        store.purgeExpired()
        XCTAssertEqual(store.items.count, 1)
    }

    func testNotSecretSavesUnmaskedAndIsRemembered() {
        copy(Fake.github)
        store.markNotSecret(store.items[0])
        XCTAssertFalse(store.isMasked(store.items[0]))
        XCTAssertTrue(indexText().contains(Fake.github))
        copy("something else"); copy(Fake.github)
        XCTAssertEqual(store.items.count, 2)
        XCTAssertFalse(store.items[0].isMemoryOnly)
        XCTAssertFalse(store.isMasked(store.items[0]))
    }

    func testKeptSecretCopiedAgainStaysKept() {
        copy(Fake.github)
        store.keep(store.items[0])
        copy("something else"); copy(Fake.github)
        XCTAssertFalse(store.items[0].isMemoryOnly)
        XCTAssertEqual(store.items[0].isKept, true)
    }

    func testMemoryOnlyEntryCannotBePinned() {
        copy(Fake.github)
        store.togglePin(store.items[0])
        XCTAssertFalse(store.items[0].isPinned)
    }

    // MARK: Copying back out

    func testCopyingSecretBackMarksItConcealed() {
        copy(Fake.github)
        store.copy(store.items[0])
        XCTAssertEqual(pasteboard.string(forType: .string), Fake.github)
        XCTAssertTrue(pasteboard.types?.contains(ClipboardHistoryStore.concealedType) ?? false)
    }

    func testCopyingOrdinaryTextBackIsNotConcealed() {
        copy("ordinary")
        store.copy(store.items[0])
        XCTAssertFalse(pasteboard.types?.contains(ClipboardHistoryStore.concealedType) ?? false)
    }

    // MARK: Search

    func testSearchDoesNotMatchHiddenCharacters() {
        copy("ANTHROPIC_API_KEY=" + Fake.anthropic)
        XCTAssertTrue(store.filtered(matching: "ExampleOnly").isEmpty)
        XCTAssertEqual(store.filtered(matching: "anthropic").count, 1)
        XCTAssertEqual(store.filtered(matching: "Terminal").count, 1)
    }

    // MARK: Pause and excluded apps

    func testPauseRecordsNothingAndResumeDoesNotBackfill() {
        store.isPaused = true
        copy("while paused")
        store.isPaused = false
        store.poll()
        XCTAssertTrue(store.items.isEmpty)
        copy("after")
        XCTAssertEqual(store.items.compactMap(\.text), ["after"])
    }

    func testExcludedAppIsNotRecorded() {
        frontmost = ("1Password", "com.1password.1password")
        copy("from the vault")
        XCTAssertTrue(store.items.isEmpty)
    }

    func testCopyThenImmediateSwitchAwayIsNotRecorded() {
        frontmost = ("Bitwarden", "com.bitwarden.desktop")
        store.poll()
        frontmost = ("Safari", "com.apple.Safari")
        copy("copied just before switching")
        XCTAssertTrue(store.items.isEmpty)
        copy("copied in Safari")
        XCTAssertEqual(store.items.compactMap(\.text), ["copied in Safari"])
    }

    func testExclusionListIsEditableAndPersists() {
        store.excludedApps = [.init(bundleID: "com.apple.Terminal", name: "Terminal")]
        copy("from terminal")
        XCTAssertTrue(store.items.isEmpty)
        store.isEnabled = false
        defaults.set(true, forKey: ClipboardHistoryStore.enabledKey)
        store = makeStore()
        XCTAssertEqual(store.excludedApps.map(\.bundleID), ["com.apple.Terminal"])
    }

    // MARK: History from before this protection

    private func writeLegacyIndex() throws {
        // Exactly the fields 1.5.0 wrote.
        let json = """
        [{"id":"11111111-1111-1111-1111-111111111111","kind":"text","text":"\(Fake.github)","sourceApp":"Code","date":800000000,"isPinned":true,"contentHash":"a"},
         {"id":"22222222-2222-2222-2222-222222222222","kind":"text","text":"\(Fake.aws)","sourceApp":"Terminal","date":800000000,"isPinned":false,"contentHash":"b"},
         {"id":"33333333-3333-3333-3333-333333333333","kind":"text","text":"just a note","date":800000000,"isPinned":false,"contentHash":"c"},
         {"id":"44444444-4444-4444-4444-444444444444","kind":"image","imageFile":"cat.png","imageSize":[4,3],"date":800000000,"isPinned":false,"contentHash":"d"}]
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("index.json"))
        store.isEnabled = false
        defaults.set(true, forKey: ClipboardHistoryStore.enabledKey)
        store = makeStore()
    }

    func testIndexFromVersion150LoadsCompletely() throws {
        try writeLegacyIndex()
        XCTAssertEqual(store.items.count, 4)
        XCTAssertEqual(store.items[2].text, "just a note")
        XCTAssertEqual(store.items[3].imageSize, CGSize(width: 4, height: 3))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertFalse(names.contains { $0.hasPrefix("index.unreadable") })
    }

    func testOldSecretsAreOfferedForReviewIncludingPinned() throws {
        try writeLegacyIndex()
        XCTAssertEqual(store.secretsAwaitingReview.compactMap(\.text), [Fake.github, Fake.aws])
        XCTAssertTrue(indexText().contains(Fake.github), "nothing is deleted before the user answers")
    }

    func testReviewDeletesCheckedAndKeepsTheRest() throws {
        try writeLegacyIndex()
        store.resolveSecretReview(deleting: [store.items[0].id])
        XCTAssertFalse(indexText().contains(Fake.github))
        XCTAssertTrue(indexText().contains(Fake.aws))
        XCTAssertTrue(store.secretsAwaitingReview.isEmpty)
        XCTAssertEqual(store.items.count, 3)
    }

    func testClearAllIncludesPinned() throws {
        try writeLegacyIndex()
        store.clearAll()
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertFalse(indexText().contains(Fake.github))
    }
}
