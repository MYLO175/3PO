import Foundation
import Observation
import AVFoundation
import Speech

/// On-device dictation with Apple's long-form dictation model (English, UK). One click starts
/// listening and it keeps listening through pauses until the human stops it. Settled phrases
/// arrive once; the phrase still being heard may change. Nothing is ever sent automatically.
@MainActor @Observable final class DictationService {
    var recording = false
    var preparing = false
    var finishing = false
    /// How loud the microphone is, 0–1, for the mic button's ring.
    var level = 0.0
    /// A short line under the message box when something needs the human; nil when all is well.
    var note: String?
    var active: Bool { recording || preparing || finishing }
    /// Receives each piece of recognised text on the main actor: settled (`true`) or still being heard.
    @ObservationIgnored var onText: ((String, Bool) -> Void)?

    static let locale = Locale(identifier: "en-GB")
    /// A safety stop in case the mic is left on.
    static let maximumListening: Duration = .seconds(15 * 60)

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var tapped = false
    @ObservationIgnored private var input: AsyncStream<AnalyzerInput>.Continuation?
    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var results: Task<Void, Never>?
    @ObservationIgnored private var limit: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()

    func start() async {
        guard !active else { return }
        let token = UUID(); generation = token; preparing = true; note = nil
        defer { if generation == token { preparing = false } }
        let speech = await withCheckedContinuation { continuation in SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) } }
        guard generation == token else { return }
        guard speech == .authorized else { note = "Speech permission is unavailable. Enable 3PO in Privacy & Security → Speech Recognition, or keep typing."; return }
        let microphone = await AVCaptureDevice.requestAccess(for: .audio)
        guard generation == token else { return }
        guard microphone else { note = "Microphone permission is denied. Enable 3PO in Privacy & Security → Microphone, or keep typing."; return }
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Self.locale) else {
            guard generation == token else { return }
            note = "On-device English (UK) dictation is unavailable on this Mac. Typed input still works; no cloud transcription is used."; return
        }
        let transcriber = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults, .frequentFinalization], attributeOptions: [])
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                guard generation == token else { return }
                note = "Getting the English (UK) dictation model ready on this Mac…"
                try await request.downloadAndInstall()
                guard generation == token else { return }
                note = nil
            }
        } catch {
            guard generation == token else { return }
            note = "The on-device English (UK) dictation model could not be installed. Typed input still works."; return
        }
        guard generation == token else { return }
        let audio = AVAudioEngine(), microphoneFormat = audio.inputNode.outputFormat(forBus: 0)
        guard microphoneFormat.sampleRate > 0, microphoneFormat.channelCount > 0 else { note = "No usable microphone input. Choose an input in Sound settings or keep typing."; return }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber], considering: microphoneFormat),
              let converter = DictationAudioConverter(from: microphoneFormat, to: format) else {
            guard generation == token else { return }
            note = "Dictation could not use this microphone's audio. Typed input still works."; return
        }
        guard generation == token else { return }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        do {
            try await analyzer.prepareToAnalyze(in: format)
            try await analyzer.start(inputSequence: stream)
        } catch {
            continuation.finish(); await analyzer.cancelAndFinishNow()
            guard generation == token else { return }
            note = "Dictation could not start. Typed input still works."; return
        }
        guard generation == token else { continuation.finish(); await analyzer.cancelAndFinishNow(); return }
        self.analyzer = analyzer; input = continuation; engine = audio
        results = Task { @MainActor [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self, self.generation == token else { return }
                    self.onText?(String(result.text.characters), result.isFinal)
                }
            } catch {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                self.cancel()
                self.note = "Dictation stopped unexpectedly. The words heard so far are kept."
            }
        }
        audio.inputNode.installTap(onBus: 0, bufferSize: 4096, format: microphoneFormat) { [weak self] buffer, _ in
            if let converted = converter.convert(buffer) { continuation.yield(AnalyzerInput(buffer: converted)) }
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var sum: Float = 0
            for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
            let decibels = 20 * log10(max(sqrt(sum / Float(buffer.frameLength)), 0.000_001))
            let level = Double(min(1, max(0, (decibels + 50) / 40)))
            Task { @MainActor in self?.level = level }
        }
        tapped = true
        do { audio.prepare(); try audio.start() }
        catch { cancel(); note = "Microphone could not start. Typed input still works."; return }
        recording = true
        limit = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: Self.maximumListening) } catch { return }
            guard let self, self.generation == token, self.recording else { return }
            await self.stop()
            self.note = "Dictation stops after 15 minutes. Click the mic to carry on."
        }
    }

    /// Stops listening and waits briefly for the last words to settle. Words already in the box stay.
    func stop() async {
        if preparing { cancel(); return }
        guard recording else { return }
        let token = generation
        releaseAudio(); finishing = true
        input?.finish(); input = nil
        let analyzer = self.analyzer, results = self.results
        let settledInTime = await Self.first(within: .seconds(4)) {
            try? await analyzer?.finalizeAndFinishThroughEndOfInput()
            await results?.value
        }
        guard generation == token else { return }
        if !settledInTime {
            results?.cancel()
            if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
            note = "The last words did not arrive in time. Check the message before sending."
        }
        self.analyzer = nil; self.results = nil; finishing = false
        generation = UUID() // Late results cannot overwrite later edits.
    }

    /// Stops at once without waiting for the last words.
    func cancel() {
        generation = UUID(); preparing = false; finishing = false
        releaseAudio(); input?.finish(); input = nil
        results?.cancel(); results = nil
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
    }

    private func releaseAudio() {
        limit?.cancel(); limit = nil
        engine?.stop()
        if tapped { engine?.inputNode.removeTap(onBus: 0); tapped = false }
        engine = nil; recording = false; level = 0
    }

    /// Runs `work`, returning true if it finished within `timeout` and false otherwise.
    private static func first(within timeout: Duration, _ work: @escaping @MainActor () async -> Void) async -> Bool {
        final class Once { var resumed = false }
        let once = Once()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let finish: @MainActor (Bool) -> Void = { value in
                guard !once.resumed else { return }
                once.resumed = true; continuation.resume(returning: value)
            }
            Task { @MainActor in await work(); finish(true) }
            Task { @MainActor in try? await Task.sleep(for: timeout); finish(false) }
        }
    }
}

/// Converts microphone buffers to the format the dictation model wants. Used on the audio thread only.
private final class DictationAudioConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    init?(from input: AVAudioFormat, to output: AVAudioFormat) {
        guard let converter = AVAudioConverter(from: input, to: output) else { return nil }
        converter.primeMethod = .none
        self.converter = converter; self.output = output
    }
    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let ratio = output.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, inputStatus in
            if supplied { inputStatus.pointee = .noDataNow; return nil }
            supplied = true; inputStatus.pointee = .haveData; return buffer
        }
        guard status != .error, converted.frameLength > 0 else { return nil }
        return converted
    }
}
