import XCTest
@testable import AnnotateCore

final class SettingsKeysTests: XCTestCase {
    func testEveryKeyMatchesTheJSONKey() throws {
        let json = try JSONSerialization.jsonObject(with: AnnotateJSON.encoder().encode(fullSettings())) as! [String: Any]
        XCTAssertEqual(Set(json.keys), Set(AnnotateSettings.Key.allCases.map(\.rawValue)),
                       "each setting has a key, and each key is a setting")
    }

    func testEveryDefaultValueRoundTrips() throws {
        let d = AnnotateSettings()
        for key in AnnotateSettings.Key.allCases {
            var s = d
            try s.set(key, to: d.value(for: key))
            XCTAssertEqual(s, d, key.rawValue)
        }
    }

    func testSetParsesAndNormalizes() throws {
        var s = AnnotateSettings()
        try s.set(.expirySeconds, to: "0")
        try s.set(.hotkey, to: "Control+Option+K")
        try s.set(.inkColor, to: "#0af")
        try s.set(.inkWidth, to: "6.5")
        try s.set(.recordMicrophone, to: "off")
        try s.set(.maxLongEdgePx, to: "1920")
        try s.set(.syncMode, to: "drive_folder")
        try s.set(.transcriptLocale, to: "de_DE")
        try s.set(.sessionsRoot, to: "~/Sessions")
        try s.set(.onboardingStep, to: "microphone")
        XCTAssertEqual(s.expirySeconds, 0)
        XCTAssertEqual(s.hotkey, "ctrl+opt+k")
        XCTAssertEqual(s.inkColor, "#00AAFF")
        XCTAssertEqual(s.inkWidth, 6.5)
        XCTAssertFalse(s.recordMicrophone)
        XCTAssertEqual(s.maxLongEdgePx, 1_920)
        XCTAssertEqual(s.syncMode, .driveFolder)
        XCTAssertEqual(s.transcriptLocale, "de-DE")
        XCTAssertEqual(s.value(for: .sessionsRoot), "~/Sessions")
        XCTAssertEqual(s.onboardingStep, .microphone)

        try s.set(.sessionsRoot, to: "default")
        try s.set(.transcriptLocale, to: "system")
        try s.set(.onboardingStep, to: "none")
        XCTAssertNil(s.sessionsRoot)
        XCTAssertNil(s.transcriptLocale)
        XCTAssertNil(s.onboardingStep)
    }

    func testInvalidValuesChangeNothing() {
        let bad: [(AnnotateSettings.Key, String)] = [
            (.expirySeconds, "-1"), (.expirySeconds, "abc"), (.hotkey, "a"), (.inkColor, "red"),
            (.inkWidth, "50"), (.recordSystemAudio, "maybe"), (.maxLongEdgePx, "1000"), (.framesPerSecond, "25"),
            (.sessionsRoot, "relative/path"), (.syncMode, "dropbox"), (.transcriptLocale, "english language"),
            (.onboardingStep, "step7"), (.wheelHoldMs, "50"), (.momentGapMs, "10"),
        ]
        for (key, value) in bad {
            var s = AnnotateSettings()
            XCTAssertThrowsError(try s.set(key, to: value), "\(key.rawValue)=\(value)")
            XCTAssertEqual(s, AnnotateSettings(), "\(key.rawValue)=\(value)")
        }
    }

    func testReset() throws {
        var s = fullSettings()
        for key in AnnotateSettings.Key.allCases { s.reset(key) }
        XCTAssertEqual(s, AnnotateSettings())
    }

    func testHexColor() {
        XCTAssertEqual(AnnotateSettings.normalizedHexColor("ff5b45"), "#FF5B45")
        XCTAssertNil(AnnotateSettings.normalizedHexColor("#12345"))
        let rgb = AnnotateSettings.rgb(fromHex: "#FF5B45")!
        XCTAssertEqual(AnnotateSettings.hex(red: rgb.red, green: rgb.green, blue: rgb.blue), "#FF5B45")
    }

    func testOnboardingStepSurvivesTheFile() throws {
        var s = AnnotateSettings()
        s.onboardingStep = .microphone
        let data = try AnnotateJSON.encoder().encode(s)
        XCTAssertEqual(try AnnotateJSON.decoder().decode(AnnotateSettings.self, from: data).onboardingStep, .microphone)
        let future = #"{"onboarding_step": "hologram"}"#
        XCTAssertNil(try AnnotateJSON.decoder().decode(AnnotateSettings.self, from: Data(future.utf8)).onboardingStep)
    }

    /// A file of an older version has no such key. Then Annotate has not heard this Mac yet.
    func testSystemAudioHeardSurvivesTheFile() throws {
        XCTAssertFalse(AnnotateSettings().systemAudioHeard)
        XCTAssertFalse(try AnnotateJSON.decoder().decode(AnnotateSettings.self, from: Data(#"{"sync_mode": "off"}"#.utf8)).systemAudioHeard)
        var s = AnnotateSettings()
        s.systemAudioHeard = true
        let data = try AnnotateJSON.encoder().encode(s)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("system_audio_heard"))
        XCTAssertTrue(try AnnotateJSON.decoder().decode(AnnotateSettings.self, from: data).systemAudioHeard)
        try s.set(.systemAudioHeard, to: "false")
        XCTAssertEqual(s.value(for: .systemAudioHeard), "false")
    }

    /// Every optional set, so the encoder writes every key.
    private func fullSettings() -> AnnotateSettings {
        var s = AnnotateSettings()
        s.sessionsRoot = "/tmp/x"
        s.transcriptLocale = "en-US"
        s.onboardingStep = .drive
        s.onboardingCompleted = true
        s.inkColor = "#123456"
        s.aiProvider = .openAICompatible
        s.aiModel = "llama"
        s.aiEndpoint = "http://localhost:11434/v1"
        return s
    }
}
