import Foundation
import AVFoundation
import Speech
import QuartzCore

/// Apple 的识别器遇到停顿就开始“新的一句”，最终结果只包含最后一句。
/// 这里把每一句结束时（带 metadata 的结果）的内容存下来，最后拼成完整的一段。
final class TranscriptAccumulator {
    private var parts: [SFTranscription] = []
    private var lastPartial: SFTranscription?

    func feed(_ r: SFSpeechRecognitionResult) {
        if r.speechRecognitionMetadata != nil || r.isFinal {
            commit(r.bestTranscription)
            lastPartial = nil
        } else {
            lastPartial = r.bestTranscription
        }
    }

    private func commit(_ t: SFTranscription) {
        let text = t.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let last = parts.last {
            // 最终结果有时会把最后一句再发一遍，去重
            if last.formattedString == t.formattedString { return }
            if let a = last.segments.first?.timestamp, let b = t.segments.first?.timestamp, a == b, a > 0 {
                parts[parts.count - 1] = t; return
            }
        }
        parts.append(t)
    }

    var isEmpty: Bool { parts.isEmpty && (lastPartial?.formattedString.isEmpty ?? true) }

    /// base：音频开头对应的全局时间
    func result(base: Double) -> (String, [Word]) {
        var all = parts
        if let p = lastPartial, !p.formattedString.isEmpty, p.formattedString != parts.last?.formattedString { all.append(p) }
        var text = ""
        var words: [Word] = []
        for t in all {
            let s = t.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, let last = text.last, !"，。！？,.!?、；;".contains(last) { text += "，" }
            text += s
            words += t.segments.filter { !$0.substring.isEmpty }.map { Word(text: $0.substring, t: base + $0.timestamp, duration: $0.duration) }
        }
        return (text, words)
    }
}

/// 录音 + 用 Mac 自带的语音识别在本机转文字（强制离线），输出带时间点的词。
final class SpeechRecorder {
    private let engine = AVAudioEngine()
    private var task: SFSpeechRecognitionTask?
    private let recognizer: SFSpeechRecognizer?
    private(set) var audioStart: Double = 0     // 第一段音频对应的全局时间
    private var gotFirstBuffer = false
    private var audioFile: AVAudioFile?
    private(set) var lastAudioURL: URL?
    private(set) var peak: Float = 0           // 这次录音的最大音量（0~1），接近 0 说明没录到声音

    // 录音中同时做一路实时识别，只用来发现“这个/那个”并当场锁定；最终文字仍以录完后的整段识别为准
    var onLive: ((String, Bool) -> Void)?
    var liveHints: [String] = []               // 实时识别的提示词（常用词表）
    /// 常用词表编译成的自定义语言模型（离线识别只认这个，普通提示词它会忽略）
    nonisolated(unsafe) static var vocabModel: SFSpeechLanguageModel.Configuration?
    nonisolated(unsafe) static var vocabKey = ""

    /// 词表变了才重新编译（几秒），结果缓存在 ~/Library/Caches
    static func prepareVocab(_ words: [String]) async {
        guard !words.isEmpty else { vocabModel = nil; vocabKey = ""; return }
        var h: UInt64 = 5381
        for b in (Lang.speechLocale + "\n" + words.joined(separator: "\n")).utf8 { h = (h &* 33) &+ UInt64(b) }
        let key = String(h, radix: 16)
        if key == vocabKey, vocabModel != nil { return }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("local.pointtalk/vocab-\(key)")
        let cfg = SFSpeechLanguageModel.Configuration(languageModel: dir.appendingPathComponent("lm"))
        let done = dir.appendingPathComponent("ok")
        if FileManager.default.fileExists(atPath: done.path) { vocabModel = cfg; vocabKey = key; return }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = SFCustomLanguageModelData(locale: Locale(identifier: Lang.speechLocale), identifier: "local.pointtalk.vocab", version: "1") {
                for w in words { SFCustomLanguageModelData.PhraseCount(phrase: w, count: 60) }
            }
            let asset = dir.appendingPathComponent("vocab.bin")
            try await data.export(to: asset)
            try await SFSpeechLanguageModel.prepareCustomLanguageModel(for: asset, clientIdentifier: "local.pointtalk", configuration: cfg)
            FileManager.default.createFile(atPath: done.path, contents: nil)
            vocabModel = cfg; vocabKey = key
        } catch {
            NSLog("PointTalk 词表编译失败: \(error)")
        }
    }      // (当前这一句的文字, 这一句是否结束)，主线程回调
    private let liveLock = NSLock()
    private var liveReq: SFSpeechAudioBufferRecognitionRequest?
    private var liveTask: SFSpeechRecognitionTask?

    private func startLive() {
        guard let recognizer else { return }
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.requiresOnDeviceRecognition = true
        r.shouldReportPartialResults = true
        r.contextualStrings = Array((["这个", "那个", "这里", "这一块", "this", "that one", "here"] + liveHints).prefix(100))
        if let m = SpeechRecorder.vocabModel { r.customizedLanguageModel = m }
        liveLock.lock(); liveReq = r; liveLock.unlock()
        liveTask = recognizer.recognitionTask(with: r) { [weak self] res, _ in
            guard let self, let res else { return }
            let text = res.bestTranscription.formattedString
            let segEnd = res.speechRecognitionMetadata != nil || res.isFinal
            DispatchQueue.main.async {
                self.onLive?(text, segEnd)
                // 识别器自己结束了这一轮，而还在录音：接着开下一轮
                if res.isFinal && self.recordingActive { self.startLive() }
            }
        }
    }

    private func stopLive() {
        liveLock.lock(); let r = liveReq; liveReq = nil; liveLock.unlock()
        r?.endAudio()
        liveTask?.cancel(); liveTask = nil
    }

    init(locale: String) {
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale))
    }

    var onDeviceAvailable: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    static func requestAuth(_ done: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { st in DispatchQueue.main.async { done(st == .authorized) } }
    }

    func start() throws {
        guard let recognizer, recognizer.isAvailable else { throw err(L("语音识别不可用", "Speech recognition is unavailable")) }
        guard recognizer.supportsOnDeviceRecognition else {
            throw err(Lang.en ? "This Mac doesn't have the offline English speech model yet. Turn on Dictation with English in System Settings → Keyboard → Dictation, wait for the download, then try again." : "这台 Mac 还没有中文离线识别模型。请到 系统设置 → 键盘 → 听写 打开听写并选中文，等它下载完再试。")
        }
        // 录音时只录不转；停止后把整段录音一次性交给识别器（更稳，53 秒约 2 秒转完）
        gotFirstBuffer = false
        recordingActive = true

        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else { throw err(L("拿不到麦克风输入（可能没有麦克风权限）", "No microphone input (microphone permission may be off)")) }
        // 同时把录音存成文件，方便排查“没听清”的情况
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pointtalk-\(UUID().uuidString).caf")
        audioFile = try? AVAudioFile(forWriting: url, settings: fmt.settings)
        lastAudioURL = audioFile == nil ? nil : url
        peak = 0
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in
            guard let self else { return }
            if !self.gotFirstBuffer {
                self.gotFirstBuffer = true
                self.audioStart = CACurrentMediaTime() - Double(buf.frameLength) / fmt.sampleRate
            }
            if let ch = buf.floatChannelData?[0] {
                var m: Float = 0
                for i in 0..<Int(buf.frameLength) { m = max(m, abs(ch[i])) }
                if m > self.peak { self.peak = m }
            }
            try? self.audioFile?.write(from: buf)
            self.liveLock.lock(); let lr = self.liveReq; self.liveLock.unlock()
            lr?.append(buf)
        }
        audioStart = CACurrentMediaTime()
        engine.prepare()
        try engine.start()
        startLive()
    }

    private var recordingActive = false

    /// 停止录音，把整段录音转成文字（在主线程回调）。时间点换算到全局时间轴。
    func stop(hints: [String] = [], _ done: @escaping (Result<(String, [Word]), Error>) -> Void) {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        stopLive()
        audioFile = nil   // 关闭文件，写入完成
        guard recordingActive, let url = lastAudioURL else { done(.failure(err(L("没有在录音", "Not recording")))); return }
        recordingActive = false
        let base = audioStart
        var delivered = false
        let deliver: (Result<(String, [Word]), Error>) -> Void = { r in
            DispatchQueue.main.async {
                guard !delivered else { return }
                delivered = true
                done(r)
            }
        }
        recognizeFile(url, hints: hints) { r in
            deliver(r.map { (text, words) in
                (text, words.map { Word(text: $0.text, t: base + $0.t, duration: $0.duration) })
            })
        }
        // 兜底：识别迟迟不返回就报错，免得卡住
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            self?.task?.cancel()
            deliver(.failure(err(L("语音识别超时", "Speech recognition timed out"))))
        }
    }

    func cancel() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        audioFile = nil
        recordingActive = false
        stopLive()
        task?.cancel()
        if let u = lastAudioURL { try? FileManager.default.removeItem(at: u) }
    }

    /// 识别一个音频文件（离线），时间从 0 开始。录音结束后和自测都走这里。
    /// hints：提示词（屏幕上出现过的文字、常用词表），让识别器更容易听对专有名词
    func recognizeFile(_ url: URL, hints: [String] = [], _ done: @escaping (Result<(String, [Word]), Error>) -> Void) {
        guard let recognizer else { done(.failure(err(L("语音识别不可用", "Speech recognition is unavailable")))); return }
        let req = SFSpeechURLRecognitionRequest(url: url)
        req.requiresOnDeviceRecognition = true
        req.addsPunctuation = true
        req.shouldReportPartialResults = true
        req.contextualStrings = Array(hints.prefix(100))
        if !hints.isEmpty, let m = SpeechRecorder.vocabModel { req.customizedLanguageModel = m }
        let acc = TranscriptAccumulator()
        var finished = false
        task = recognizer.recognitionTask(with: req) { result, error in
            if finished { return }
            if let result { acc.feed(result) }
            if let result, result.isFinal {
                finished = true
                done(.success(acc.result(base: 0)))
            } else if let error {
                finished = true
                done(acc.isEmpty ? .failure(error) : .success(acc.result(base: 0)))
            }
        }
    }
}

func err(_ msg: String) -> NSError { NSError(domain: "PointTalk", code: 1, userInfo: [NSLocalizedDescriptionKey: msg]) }
