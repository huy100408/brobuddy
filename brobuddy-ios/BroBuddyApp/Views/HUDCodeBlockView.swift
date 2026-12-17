import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

public struct HUDCodeBlockView: View {
    public let code: String
    public let language: String

    @State private var isRunning: Bool = false
    @State private var executionOutput: String? = nil
    @State private var executionExitCode: Int32? = nil
    @State private var executionDuration: Double? = nil
    @State private var isOutputExpanded: Bool = false
    @State private var isCopied: Bool = false

    public init(code: String, language: String) {
        self.code = code
        self.language = language
    }

    private var normalizedLang: String {
        let lang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lang.isEmpty ? "code" : lang
    }

    private var canExecute: Bool {
        #if os(macOS)
        let executableLanguages: Set<String> = [
            "python", "py", "python3", "bash", "sh", "zsh", "shell",
            "javascript", "js", "node", "swift", "ruby", "rb"
        ]
        return executableLanguages.contains(normalizedLang)
        #else
        return false
        #endif
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // macOS / VisionOS Style Window Header Bar
            HStack(spacing: 8) {
                // Window Traffic Lights
                HStack(spacing: 5) {
                    Circle().fill(Color(red: 1.0, green: 0.36, blue: 0.34)).frame(width: 8, height: 8)
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 8, height: 8)
                    Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.38)).frame(width: 8, height: 8)
                }
                .padding(.leading, 4)

                // Language Badge
                Text(normalizedLang.uppercased())
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundColor(BroBuddyTheme.cyanPrimary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(BroBuddyTheme.cyanPrimary.opacity(0.12), in: Capsule())

                Spacer()

                // "Run & Test" Action Button
                if canExecute {
                    Button {
                        runCode()
                    } label: {
                        HStack(spacing: 4) {
                            if isRunning {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.7)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 8))
                            }
                            Text(isRunning ? "Testing…" : "Run & Test")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                        }
                        .foregroundColor(BroBuddyTheme.emeraldReady)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(BroBuddyTheme.emeraldReady.opacity(0.15))
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(BroBuddyTheme.emeraldReady.opacity(0.4), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isRunning)
                    .help("Execute this code snippet and view stdout in the HUD console")
                }

                // Copy Code Button
                Button {
                    copyCode()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        Text(isCopied ? "Copied" : "Copy")
                    }
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(isCopied ? BroBuddyTheme.emeraldReady : BroBuddyTheme.textMuted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.06))
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .help("Copy code to clipboard")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(red: 0.10, green: 0.12, blue: 0.15))

            Divider().background(Color.white.opacity(0.10))

            // Code Content
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Color(red: 0.90, green: 0.93, blue: 0.96))
                    .lineSpacing(3)
                    .padding(12)
                    .textSelection(.enabled)
            }
            .background(Color(red: 0.06, green: 0.07, blue: 0.09))

            // Expandable Execution Console Drawer (when run is executed)
            if isOutputExpanded, let output = executionOutput {
                VStack(alignment: .leading, spacing: 0) {
                    Divider().background(Color.white.opacity(0.12))

                    // Console Header Bar
                    HStack {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(executionExitCode == 0 ? BroBuddyTheme.emeraldReady : BroBuddyTheme.crimsonAlert)
                                .frame(width: 7, height: 7)

                            Text(executionExitCode == 0 ? "SUCCESS" : "EXIT CODE \(executionExitCode ?? -1)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundColor(executionExitCode == 0 ? BroBuddyTheme.emeraldReady : BroBuddyTheme.crimsonAlert)

                            if let dur = executionDuration {
                                Text(String(format: "(%.2fs)", dur))
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()

                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                                isOutputExpanded = false
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(red: 0.09, green: 0.10, blue: 0.12))

                    // Console stdout / stderr
                    ScrollView(.vertical, showsIndicators: true) {
                        Text(output.isEmpty ? "(Process executed with no output)" : output)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(executionExitCode == 0 ? Color(white: 0.88) : BroBuddyTheme.crimsonAlert)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    .background(Color.black.opacity(0.95))
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
    }

    private func copyCode() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        #else
        UIPasteboard.general.string = code
        #endif
        withAnimation { isCopied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation { isCopied = false }
        }
    }

    private func runCode() {
        #if os(macOS)
        guard !isRunning else { return }
        isRunning = true
        let startTime = CFAbsoluteTimeGetCurrent()

        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            let lang = self.normalizedLang
            var executable = "/bin/bash"
            var arguments: [String] = []

            if ["python", "py", "python3"].contains(lang) {
                executable = "/usr/bin/python3"
                arguments = ["-c", self.code]
            } else if ["javascript", "js", "node"].contains(lang) {
                executable = "/usr/local/bin/node"
                if !FileManager.default.fileExists(atPath: executable) {
                    executable = "/opt/homebrew/bin/node"
                }
                arguments = ["-e", self.code]
            } else if ["swift"].contains(lang) {
                executable = "/usr/bin/swift"
                arguments = ["-e", self.code]
            } else if ["zsh"].contains(lang) {
                executable = "/bin/zsh"
                arguments = ["-c", self.code]
            } else {
                executable = "/bin/bash"
                arguments = ["-c", self.code]
            }

            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments

            // Enforce 15-second safety timeout on interactive code testing
            let timeoutTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
            timeoutTimer.schedule(deadline: .now() + 15.0)
            timeoutTimer.setEventHandler {
                if process.isRunning {
                    process.terminate()
                }
            }
            timeoutTimer.resume()

            do {
                try process.run()
                process.waitUntilExit()
                timeoutTimer.cancel()

                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let outputStr = String(data: data, encoding: .utf8) ?? "(Unable to decode output)"
                let duration = CFAbsoluteTimeGetCurrent() - startTime
                let exitCode = process.terminationStatus

                DispatchQueue.main.async {
                    self.isRunning = false
                    self.executionOutput = outputStr
                    self.executionExitCode = exitCode
                    self.executionDuration = duration
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        self.isOutputExpanded = true
                    }
                }
            } catch {
                let duration = CFAbsoluteTimeGetCurrent() - startTime
                DispatchQueue.main.async {
                    self.isRunning = false
                    self.executionOutput = "Execution Error: \(error.localizedDescription)"
                    self.executionExitCode = -1
                    self.executionDuration = duration
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        self.isOutputExpanded = true
                    }
                }
            }
        }
        #endif
    }
}
