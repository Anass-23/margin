import Foundation

enum GlobalDictationTests {
    static func run() async -> SuiteSummary {
        await runSuite("GlobalDictationTests") { suite in
            suite.test("HotkeyTriggerLogic push-to-talk stops on release after hold threshold") {
                var logic = HotkeyTriggerLogic(holdThreshold: 0.30)
                expectEqual(logic.handleKeyDown(at: 10.0), .start, "initial keyDown starts recording")
                expect(logic.isRecording, "should be recording while key is held")
                expect(!logic.isHandsFree, "should not be hands-free while held")

                // Duplicate keyDown while already down is ignored
                expectEqual(logic.handleKeyDown(at: 10.1), .none, "duplicate keyDown ignored")

                // Release after 0.45s (>= 0.30s) stops immediately
                expectEqual(logic.handleKeyUp(at: 10.45), .stop, "release after hold stops recording")
                expect(!logic.isRecording, "should be idle after push-to-talk release")
            }

            suite.test("HotkeyTriggerLogic quick tap enters hands-free mode until second tap") {
                var logic = HotkeyTriggerLogic(holdThreshold: 0.30)
                expectEqual(logic.handleKeyDown(at: 20.0), .start, "first tap down starts recording")
                expectEqual(logic.handleKeyUp(at: 20.12), .none, "quick release (<0.30s) stays recording")
                expect(logic.isRecording, "remains recording in hands-free mode")
                expect(logic.isHandsFree, "marked as hands-free after quick tap")

                // Second tap stops dictation
                expectEqual(logic.handleKeyDown(at: 23.0), .stop, "second tap stops hands-free recording")
                expectEqual(logic.handleKeyUp(at: 23.1), .none, "release of second tap does nothing")
                expect(!logic.isRecording, "idle after second tap")
                expect(!logic.isHandsFree, "hands-free cleared after stop")
            }

            suite.test("HotkeyTriggerLogic Escape cancels active dictation and resets cleanly") {
                var logic = HotkeyTriggerLogic(holdThreshold: 0.30)
                expectEqual(logic.handleEscape(), .none, "Escape while idle is a no-op")

                _ = logic.handleKeyDown(at: 1.0)
                _ = logic.handleKeyUp(at: 1.1)
                expect(logic.isRecording, "active before Escape")

                expectEqual(logic.handleEscape(), .cancel, "Escape cancels active recording")
                expect(!logic.isRecording, "idle after Escape")
                expect(!logic.isHandsFree, "hands-free cleared after Escape")
                expectEqual(logic.handleKeyDown(at: 2.0), .start, "can immediately start again after Escape")
            }

            suite.test("DictationPolisher prompt includes personal vocabulary glossary and sanitizes output") {
                let withoutVocab = DictationPolisher.systemPrompt(vocabulary: [])
                expect(!withoutVocab.contains("Key vocabulary"), "no glossary when vocabulary is empty")

                let withVocab = DictationPolisher.systemPrompt(vocabulary: ["CoreAudio", "Margin", "TSan"])
                expect(withVocab.contains("CoreAudio, Margin, TSan"), "glossary includes personal vocabulary terms")

                expectEqual(
                    DictationPolisher.sanitizeModelOutput("  \"Hello world.\"  ", fallback: "hello world"),
                    "Hello world.",
                    "strips accidental straight quotes"
                )
                expectEqual(
                    DictationPolisher.sanitizeModelOutput("“Ship it today.”", fallback: "ship it"),
                    "Ship it today.",
                    "strips accidental curly quotes"
                )
                expectEqual(
                    DictationPolisher.sanitizeModelOutput("   \n  ", fallback: "raw whisper fallback"),
                    "raw whisper fallback",
                    "falls back to raw Whisper when model output is blank"
                )
            }

            suite.test("DictationHotkey metadata distinguishes modifier-only vs key-combo shortcuts") {
                expect(DictationHotkey.rightOption.isModifierOnly, "Right Option is modifier-only")
                expect(DictationHotkey.globeFn.isModifierOnly, "Fn is modifier-only")
                expect(!DictationHotkey.optionSpace.isModifierOnly, "Option+Space is a key combo")
                expect(!DictationHotkey.controlSpace.isModifierOnly, "Control+Space is a key combo")
                expectEqual(DictationHotkey.rightOption.keyCode, 61, "Right Option virtual keyCode")
                expectEqual(DictationHotkey.globeFn.keyCode, 63, "Fn virtual keyCode")
            }
        }
    }
}
