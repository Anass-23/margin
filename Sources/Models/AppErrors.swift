import Foundation

enum AudioCaptureError: LocalizedError, Sendable, Equatable {
    case noMicrophoneAvailable
    case microphonePermissionDenied
    case invalidFormat(deviceName: String)
    case unsupportedSampleRate(trackName: String, sampleRate: Int)
    case ioProcAttachFailed(deviceName: String, status: Int32)
    case deviceStartFailed(deviceName: String, status: Int32)
    case systemAudioPermissionRequired(status: Int32)
    case tapCreationFailed(status: Int32)
    case targetAppMissing
    case noAudioBuffersReceived
    case diskFull
    case interrupted(String)

    var errorDescription: String? {
        switch self {
        case .noMicrophoneAvailable:
            return "No microphone is available. Connect an audio input device and try again."
        case .microphonePermissionDenied:
            return "Microphone access is turned off. Allow Margin in System Settings → Privacy & Security → Microphone."
        case .invalidFormat(let deviceName):
            return "Microphone '\(deviceName)' reported an unsupported audio format. Choose another input device or reconnect it."
        case .unsupportedSampleRate(let trackName, let sampleRate):
            return "Unsupported sample rate (\(sampleRate) Hz) on \(trackName) audio track."
        case .ioProcAttachFailed(let deviceName, let status):
            return "Could not attach audio capture callback to '\(deviceName)' (CoreAudio status \(status))."
        case .deviceStartFailed(let deviceName, let status):
            return "Could not start audio capture on '\(deviceName)' (CoreAudio status \(status)). Check that another app hasn't locked the device."
        case .systemAudioPermissionRequired(let status):
            return "System audio capture requires permission (CoreAudio status \(status)). Enable Margin in System Settings → Privacy & Security → Screen & System Audio Recording."
        case .tapCreationFailed(let status):
            return "Could not create system audio tap (CoreAudio status \(status)). Restart the call app or re-enable audio capture permission."
        case .targetAppMissing:
            return "Choose the app carrying the call, or switch capture mode to Meeting."
        case .noAudioBuffersReceived:
            return "No audio samples were received during the recording. Check your microphone and audio routing."
        case .diskFull:
            return "Recording stopped: disk is almost full. Everything recorded so far was saved. Free up disk space before starting a new recording."
        case .interrupted(let reason):
            return reason.isEmpty ? "Audio recording was interrupted." : "Audio recording was interrupted: \(reason)"
        }
    }
}

enum WhisperError: LocalizedError, Sendable, Equatable {
    case modelMissing(String)
    case modelLoadFailed(String)
    case decodeFailed(status: Int32)
    case noSpeechRecognized
    case cancelled
    case unsupportedAudioFormat(String)
    case invalidModelFile(String)

    var errorDescription: String? {
        switch self {
        case .modelMissing(let model):
            return "Whisper model '\(model)' is not downloaded. Download it in Settings → Whisper before transcribing."
        case .modelLoadFailed(let model):
            return "Whisper could not load model '\(model)'. Re-download the model in Settings → Whisper or choose a smaller model."
        case .decodeFailed(let status):
            return "Whisper transcription failed while decoding audio (status \(status)). Try re-transcribing or switching Whisper models."
        case .noSpeechRecognized:
            return "No speech was recognized in the recorded audio tracks."
        case .cancelled:
            return "Transcription was cancelled."
        case .unsupportedAudioFormat(let detail):
            return detail.isEmpty
                ? "The recorded audio file uses an unsupported format."
                : "Unsupported audio format: \(detail)"
        case .invalidModelFile(let filename):
            return "Invalid Whisper model file '\(filename)'. Choose a valid whisper.cpp ggml-*.bin model."
        }
    }
}

enum OllamaError: LocalizedError, Sendable, Equatable {
    case offline
    case notInstalled
    case modelMissing(String)
    case serverError(String)
    case invalidResponse(String)
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .offline:
            return "Ollama is offline. Open Settings (⌘,) to start Ollama or run 'ollama serve'."
        case .notInstalled:
            return "Ollama is not installed on this Mac. Install Ollama from ollama.com or open Settings (⌘,) for setup steps."
        case .modelMissing(let model):
            return "Model '\(model)' is not installed in Ollama. Pull it in Settings or run: ollama pull \(model)"
        case .serverError(let detail):
            return detail.isEmpty ? "Ollama reported an internal server error." : "Ollama error: \(detail)"
        case .invalidResponse(let detail):
            return detail.isEmpty
                ? "Ollama returned an invalid or unexpected response."
                : "Ollama returned an invalid response: \(detail)"
        case .httpStatus(let code):
            return "Ollama request failed with HTTP status \(code). Check that Ollama is running and up to date."
        }
    }
}

enum StorageError: LocalizedError, Sendable, Equatable {
    case saveFailed(file: String, reason: String)
    case loadFailed(file: String, reason: String)
    case exportFailed(String)
    case attachmentCopyFailed(file: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .saveFailed(let file, let reason):
            return "Could not save '\(file)': \(reason)"
        case .loadFailed(let file, let reason):
            return "Could not load '\(file)': \(reason)"
        case .exportFailed(let reason):
            return reason.isEmpty ? "Could not export note." : "Export failed: \(reason)"
        case .attachmentCopyFailed(let file, let reason):
            return "Could not attach '\(file)': \(reason)"
        }
    }
}
