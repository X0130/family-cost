import SwiftUI
import Speech
import AVFoundation

@MainActor
final class VoiceCapture: ObservableObject {
    enum Phase { case idle, requesting, listening, finishing }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var partial = ""
    @Published private(set) var error = ""
    @Published private(set) var denied = false
    @Published private(set) var completion = 0
    private(set) var confidence:Float = 0
    private var token = UUID()
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var timeout: Task<Void,Never>?
    private var silence: Task<Void,Never>?
    private var sessionActive = false
    var active: Bool { phase != .idle }

    private var manualEnd = false
    func begin(hold:Bool = false) {
        guard !active else { return }
        manualEnd = hold
        error = ""
        denied = false
        confidence = 0
        partial = ""
        phase = .requesting
        let current = UUID()
        token = current
        Task {
            let authorization = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning:$0) }
            }
            guard current == token else { return }
            guard authorization == .authorized else {
                denied = true
                fail("未获得语音识别权限，可到设置中开启，或直接打字。")
                return
            }
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard current == token else { return }
            guard allowed else {
                denied = true
                fail("请在设置中允许使用麦克风，或直接打字。")
                return
            }
            guard UIApplication.shared.applicationState != .background else { cancel(); return }
            do { try listen(current) }
            catch { fail("麦克风暂时不可用，请结束通话或检查音频设备后重试。") }
        }
    }

    private func listen(_ current:UUID) throws {
        guard let recognizer = SFSpeechRecognizer(locale:Locale(identifier:"zh-CN")),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            fail("本机普通话识别暂不可用，可使用键盘听写或手动输入。")
            return
        }
        self.recognizer = recognizer
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record,mode:.measurement,options:[])
        try session.setActive(true)
        sessionActive = true
        let audio = AVAudioEngine()
        let node = audio.inputNode
        let format = node.outputFormat(forBus:0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw LedgerError("无音频输入") }
        let stream = SFSpeechAudioBufferRecognitionRequest()
        stream.requiresOnDeviceRecognition = true
        stream.shouldReportPartialResults = true
        stream.taskHint = .dictation
        stream.contextualStrings = ["宠物洗澡","花费了","打车","早餐","工资到账","话费","买菜"]
        request = stream
        node.installTap(onBus:0,bufferSize:1024,format:format) { buffer,_ in stream.append(buffer) }
        engine = audio
        recognition = recognizer.recognitionTask(with:stream) { [weak self] result, failure in
            let words = result?.bestTranscription.formattedString ?? ""
            let final = result?.isFinal == true
            let certainty = result?.bestTranscription.segments.map(\.confidence).min() ?? 0
            Task { @MainActor in
                guard let self, current == self.token else { return }
                if !words.isEmpty && words != self.partial {
                    self.partial = words
                    self.silence?.cancel()
                    if self.phase == .listening && !self.manualEnd {
                        self.silence = Task { [weak self] in
                            do { try await Task.sleep(for:.seconds(1.8)) } catch { return }
                            self?.finish()
                        }
                    }
                }
                if final && !words.isEmpty { self.confidence = certainty; self.accept() }
                else if failure != nil { self.fail("没听清，请重说或编辑文字后识别。") }
            }
        }
        audio.prepare()
        try audio.start()
        phase = .listening
        timeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(25)) } catch { return }
            self?.finish()
        }
    }
    func finish() {
        guard phase == .listening else { return }
        phase = .finishing
        stopAudio()
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(3)) } catch { return }
            self?.fail("识别超时，请核对文字后点识别。")
        }
    }
    private func accept() {
        guard !partial.isEmpty else { fail("没听到内容，请再试一次。"); return }
        cancel()
        completion += 1
    }
    private func fail(_ reason:String) {
        error = reason
        cancel()
    }
    private func stopAudio() {
        silence?.cancel()
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus:0)
            self.engine = nil
            request?.endAudio()
        }
        if sessionActive {
            try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
            sessionActive = false
        }
    }
    func cancel() {
        token = UUID()
        timeout?.cancel()
        stopAudio()
        recognition?.cancel()
        recognition = nil
        request = nil
        recognizer = nil
        phase = .idle
    }
}
