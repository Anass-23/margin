import Foundation

@main
struct TestRunner {
    static func main() async {
        var summaries: [SuiteSummary] = []
        summaries.append(await CoreModelTests.run())
        summaries.append(await AudioRingBufferTests.run())
        summaries.append(await AudioTrackWriterTests.run())
        summaries.append(await AudioResilienceTests.run())
        summaries.append(await WhisperPipelineTests.run())
        summaries.append(await LiveWhisperWindowingTests.run())
        summaries.append(await OllamaClientTests.run())
        summaries.append(await ObservableStoreTests.run())
        summaries.append(await LifecycleAndUXTests.run())
        summaries.append(await GlobalDictationTests.run())
        summaries.append(await EndToEndAudioTests.run())
        finishTestRun(summaries)
    }
}
