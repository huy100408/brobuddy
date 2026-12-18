import SwiftUI
#if os(macOS)
import AppKit
import AVFoundation
import Speech
#endif

@main
public struct BroBuddyApp: App {
    static let mainWindowID = "main"
    #if os(macOS)
    @NSApplicationDelegateAdaptor(DesktopAppDelegate.self) private var appDelegate
    @StateObject private var desktopSession = DesktopSessionServices.shared
    @StateObject private var appUpdates = AppUpdateService()
    @State private var showUpdateOffer = false
    #endif

    public init() {
        #if os(macOS)
        #if DEBUG
        BuddySnapshots.runIfRequested()
        #endif
        if CommandLine.arguments.contains("--stt-daemon") {
            AppleSpeechCLI.runDaemon()
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--transcribe"),
           CommandLine.arguments.indices.contains(idx + 1) {
            let locale = CommandLine.arguments.indices.contains(idx + 2)
                ? CommandLine.arguments[idx + 2] : "en-US"
            AppleSpeechCLI.transcribeAndExit(file: CommandLine.arguments[idx + 1], locale: locale)
        }
        DispatchQueue.main.async {
            DesktopVoiceBridge.shared.applyActivationPolicy()
            NSApplication.shared.activate(ignoringOtherApps: true)
            if let iconURL = Bundle.main.url(forResource: "BroBuddy", withExtension: "icns"),
               let icon = NSImage(contentsOf: iconURL) {
                NSApplication.shared.applicationIconImage = icon
            } else if let icon = BuddyArt.image("buddy-logo") {
                NSApplication.shared.applicationIconImage = icon
            }
        }
        #endif
    }

    public var body: some Scene {
        WindowGroup("BroBuddy", id: Self.mainWindowID) {
            #if os(macOS)
            TermsGate {
                MainTabView()
                    .environmentObject(desktopSession)
                    .environmentObject(appUpdates)
                    .task {
                        ServerBootstrap.ensureBackend()
                        await appUpdates.checkForUpdates()
                        if case .available = appUpdates.state { showUpdateOffer = true }
                    }
                    .sheet(isPresented: $showUpdateOffer) {
                        VStack(spacing: 16) {
                            AppUpdateView(service: appUpdates)
                            Button("Not now") { showUpdateOffer = false }
                        }
                        .padding(24)
                        .frame(width: 480)
                    }
            }
            .frame(minWidth: 1020, minHeight: 700)
            .onAppear { NSApplication.shared.activate(ignoringOtherApps: true) }
            #else
            TermsGate { MainTabView() }
            #endif
        }
        #if os(macOS)
        .commands { BuddyHelpCommands() }
        #endif
        #if os(macOS)
        MenuBarExtra {
            MenuBarView(bridge: .shared)
        } label: {
            MenuBarStatusIcon(bridge: .shared)
        }
        .menuBarExtraStyle(.window)
        #endif
    }
}

#if os(macOS)
final class DesktopAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// Starts the existing backend; checking updates never executes an installer.
enum ServerBootstrap {

    static func ensureBackend() {
        DispatchQueue.global(qos: .background).async {
            run(path: "/bin/bash", args: [launcher(), "ensure"])
        }
    }

    private static func launcher() -> String {
        let candidates = ServerProcessManager.launcherCandidates(home: NSHomeDirectory())
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? candidates[1]
    }

    @discardableResult
    private static func run(path: String, args: [String]) -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = args
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus
        } catch {
            return -1
        }
    }
}

/// Same SFSpeechRecognizer + live audio-buffer path the HUD uses.
enum AppleSpeechCLI {
    static func transcribeAndExit(file path: String, locale: String) -> Never {
        authorize()
        let pair = transcribe(path: path, locale: locale, timeout: 8)
        let out = pair.0.trimmingCharacters(in: .whitespacesAndNewlines)
        if !out.isEmpty {
            fputs(out + "\n", stdout)
            fflush(stdout)
            exit(0)
        }
        fputs((pair.1.isEmpty ? "empty" : pair.1) + "\n", stderr)
        exit(1)
    }

    static func runDaemon() -> Never {
        authorize()
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: "en-US")), rec.isAvailable,
              let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1) else {
            fputs("ERR unavailable\n", stdout)
            fflush(stdout)
            exit(1)
        }
        let live = LiveSTT(recognizer: rec, format: format)
        fputs("READY\n", stdout)
        fflush(stdout)
        DispatchQueue.global(qos: .userInitiated).async {
            while let line = readLine(strippingNewline: true) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed == "PING" {
                    fputs("PONG\n", stdout)
                    fflush(stdout)
                    continue
                }
                if trimmed == "START" {
                    DispatchQueue.main.sync { live.start() }
                    continue
                }
                if trimmed.hasPrefix("PCM ") {
                    let b64 = String(trimmed.dropFirst(4))
                    if let data = Data(base64Encoded: b64) {
                        DispatchQueue.main.sync { live.append(data) }
                    }
                    continue
                }
                if trimmed == "END" {
                    let text = live.end(timeout: 1.5)
                    let out = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !out.isEmpty {
                        fputs("FINAL \(out)\n", stdout)
                    } else {
                        fputs("ERR empty\n", stdout)
                    }
                    fflush(stdout)
                    continue
                }
                let pair = transcribe(path: trimmed, locale: "en-US", timeout: 6)
                let out = pair.0.trimmingCharacters(in: .whitespacesAndNewlines)
                if !out.isEmpty {
                    fputs("OK \(out)\n", stdout)
                } else {
                    fputs("ERR \(pair.1.isEmpty ? "empty" : pair.1)\n", stdout)
                }
                fflush(stdout)
            }
            exit(0)
        }
        RunLoop.main.run()
        exit(0)
    }

    private static func authorize() {
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        SFSpeechRecognizer.requestAuthorization { status in
            ok = (status == .authorized)
            sem.signal()
        }
        spin(sem, seconds: 6)
        if !ok {
            fputs("ERR not authorized\n", stdout)
            fflush(stdout)
            exit(1)
        }
    }

    private static func transcribe(path: String, locale: String, timeout: Double) -> (String, String) {
        let sem = DispatchSemaphore(value: 0)
        var text = ""
        var err = ""
        let work = {
            recognize(path: path, locale: locale) { out, message in
                text = out
                err = message
                sem.signal()
            }
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
        spin(sem, seconds: timeout)
        return (text, err)
    }

    private static func recognize(path: String, locale: String, done: @escaping (String, String) -> Void) {
        guard FileManager.default.fileExists(atPath: path) else {
            done("", "missing file")
            return
        }
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: locale)), rec.isAvailable else {
            done("", "unavailable")
            return
        }
        guard let buffer = loadBuffer(url: URL(fileURLWithPath: path)) else {
            done("", "bad wav")
            return
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        var best = ""
        var finished = false
        func finish(_ t: String, _ e: String) {
            guard !finished else { return }
            finished = true
            done(t, e)
        }
        rec.recognitionTask(with: req) { result, error in
            if let result {
                best = result.bestTranscription.formattedString
                if result.isFinal { finish(best, "") }
            } else {
                finish(best, error?.localizedDescription ?? "fail")
            }
        }
        req.append(buffer)
        req.endAudio()
    }

    private static func loadBuffer(url: URL) -> AVAudioPCMBuffer? {
        do {
            let file = try AVAudioFile(forReading: url)
            let frames = AVAudioFrameCount(file.length)
            guard frames > 0,
                  let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
                return nil
            }
            try file.read(into: buf)
            return buf
        } catch {
            return nil
        }
    }

    fileprivate static func spin(_ sem: DispatchSemaphore, seconds: Double) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if sem.wait(timeout: .now() + 0.02) == .success { return }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }
}

final class LiveSTT {
    private let rec: SFSpeechRecognizer
    private let format: AVAudioFormat
    private var req: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var best = ""
    private var finalSem = DispatchSemaphore(value: 0)
    private var gotFinal = false

    init(recognizer: SFSpeechRecognizer, format: AVAudioFormat) {
        self.rec = recognizer
        self.format = format
    }

    func start() {
        task?.cancel()
        req = nil
        task = nil
        best = ""
        gotFinal = false
        finalSem = DispatchSemaphore(value: 0)
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        req = request
        task = rec.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result {
                self.best = result.bestTranscription.formattedString
                if result.isFinal { self.markFinal() }
            } else {
                self.markFinal()
            }
        }
    }

    func append(_ pcm: Data) {
        guard let req, let buf = Self.buffer(pcm: pcm, format: format) else { return }
        req.append(buf)
    }

    func end(timeout: Double) -> String {
        if Thread.isMainThread {
            req?.endAudio()
        } else {
            DispatchQueue.main.sync { self.req?.endAudio() }
        }
        AppleSpeechCLI.spin(finalSem, seconds: timeout)
        let text = best
        if Thread.isMainThread {
            task?.cancel()
            req = nil
            task = nil
        } else {
            DispatchQueue.main.sync {
                self.task?.cancel()
                self.req = nil
                self.task = nil
            }
        }
        return text
    }

    private func markFinal() {
        guard !gotFinal else { return }
        gotFinal = true
        finalSem.signal()
    }

    private static func buffer(pcm: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let n = pcm.count / 2
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else {
            return nil
        }
        buf.frameLength = AVAudioFrameCount(n)
        guard let dst = buf.floatChannelData?[0] else { return nil }
        pcm.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<n {
                dst[i] = Float(src[i]) / 32768.0 * 0.45
            }
        }
        return buf
    }
}
#endif
