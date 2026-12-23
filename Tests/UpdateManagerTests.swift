import Foundation

enum UpdateManagerTests {
    static func run() async -> SuiteSummary {
        await runSuite("UpdateManagerTests") { suite in
            suite.test("UpdateConfiguration rejects placeholder keys, empty keys, and non-HTTPS feed URLs") {
                expect(
                    !UpdateConfiguration.isConfigured(
                        feedURLString: "https://raw.githubusercontent.com/Anass-23/margin/appcast/appcast.xml",
                        publicEDKey: UpdateConfiguration.placeholderPublicKey
                    ),
                    "placeholder Ed25519 key must not enable Sparkle"
                )
                expect(
                    !UpdateConfiguration.isConfigured(
                        feedURLString: "https://raw.githubusercontent.com/Anass-23/margin/appcast/appcast.xml",
                        publicEDKey: "   "
                    ),
                    "blank Ed25519 key must not enable Sparkle"
                )
                expect(
                    !UpdateConfiguration.isConfigured(
                        feedURLString: "http://example.com/appcast.xml",
                        publicEDKey: "ValidBase64PublicKeyExample12345="
                    ),
                    "insecure HTTP feed URL must be rejected"
                )
                expect(
                    UpdateConfiguration.isConfigured(
                        feedURLString: "https://raw.githubusercontent.com/Anass-23/margin/appcast/appcast.xml",
                        publicEDKey: "ValidBase64PublicKeyExample12345="
                    ),
                    "valid HTTPS feed + real Ed25519 key enables Sparkle"
                )
            }

            suite.test("UpdateConfiguration blocks update restart while recording or transitioning") {
                expect(
                    UpdateConfiguration.canRestartNow(isRecording: false, isBusyTransitioning: false),
                    "idle state allows restart"
                )
                expect(
                    !UpdateConfiguration.canRestartNow(isRecording: true, isBusyTransitioning: false),
                    "active recording blocks restart"
                )
                expect(
                    !UpdateConfiguration.canRestartNow(isRecording: false, isBusyTransitioning: true),
                    "busy audio transition blocks restart"
                )
            }
        }
    }
}
