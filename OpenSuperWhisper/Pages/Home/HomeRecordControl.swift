import AppKit
import SwiftUI
import UniformTypeIdentifiers
import OpenSuperWhisperCore

/// The floating control at the bottom of Home: the trigger on the left (opens the dictation
/// settings), the big record button in the middle, Import on the right, with no backing behind
/// the three. The engine error and the
/// last transient error sit just above it.
struct HomeRecordControl: View {
    @ObservedObject var viewModel: ContentViewModel
    @ObservedObject private var transcription = TranscriptionService.shared
    @ObservedObject private var queue = TranscriptionQueue.shared
    @ObservedObject private var streaming = StreamingTranscriptionController.shared
    let trigger: HomeTriggerSummary?

    /// A take recorded from this window shows its length here, and streams its words when the
    /// engine does, as the bubble shows them for the shortcut's takes.
    private var showsLiveText: Bool { viewModel.isRecording }

    var body: some View {
        VStack(spacing: 10) {
            if let engineError = transcription.engineError {
                ControlNotice(text: engineError, retry: { transcription.reloadEngine() })
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if let errorMessage = viewModel.errorMessage {
                ControlNotice(text: errorMessage, retry: nil)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if showsLiveText {
                HomeLiveText(confirmed: streaming.confirmedText, volatile: streaming.volatileText,
                             duration: viewModel.recordingDuration,
                             streams: IndicatorViewModel.shouldUseLiveStreaming)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            pill
        }
        .animation(.easeInOut(duration: 0.2), value: showsLiveText)
        .animation(.easeInOut, value: transcription.engineError)
        .animation(.easeInOut, value: viewModel.errorMessage)
    }

    private var pill: some View {
        HStack(spacing: 0) {
            ControlSegment(edge: .leading, action: { AppNavigation.shared.openSettings(.dictation) }) {
                triggerGlyph
                Text(triggerMode)
            }
            .help(trigger.map { String(localized: "Shortcut: \($0.label). Change it in Settings.") }
                  ?? String(localized: "Set a shortcut in Settings"))
            recordButton
                .zIndex(1)
            ControlSegment(edge: .trailing, action: importFiles) {
                Image(systemName: "square.and.arrow.down")
                    .scaledFont(size: 18, weight: .medium)
                    .foregroundColor(STheme.accent)
                Text("Import")
            }
            .help("Transcribe audio or video files")
        }
    }

    @ViewBuilder private var triggerGlyph: some View {
        switch trigger?.glyph {
        case .text(let text):
            Text(text)
                .scaledFont(size: 19, weight: .medium)
                .foregroundColor(STheme.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        case .symbol(let name):
            Image(systemName: name)
                .scaledFont(size: 18, weight: .medium)
                .foregroundColor(STheme.accent)
        case nil:
            Image(systemName: "keyboard")
                .scaledFont(size: 18, weight: .medium)
                .foregroundColor(STheme.accent)
        }
    }

    private var triggerMode: LocalizedStringKey {
        guard let trigger else { return "Shortcut" }
        return trigger.holds ? "Hold" : "Press"
    }

    private var isBusy: Bool {
        viewModel.state == .decoding || viewModel.state == .connecting || transcription.isLoading
    }

    /// Same conditions as the record button before the redesign.
    private var isDisabled: Bool {
        transcription.isLoading || transcription.isTranscribing || queue.isProcessing
            || viewModel.state == .decoding || transcription.engineError != nil
    }

    private var recordButton: some View {
        Button {
            if viewModel.isRecording {
                viewModel.startDecoding()
            } else {
                viewModel.startRecording()
            }
        } label: {
            RecordButtonFace(isRecording: viewModel.isRecording, isBusy: isBusy)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(viewModel.isRecording ? "Stop and transcribe" : "Record")
        .accessibilityLabel(viewModel.isRecording ? Text("Stop recording") : Text("Start recording"))
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: viewModel.isRecording)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: viewModel.state)
    }

    private func importFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = FileDropHandler.acceptedTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Transcribe")
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in
                for url in urls {
                    await TranscriptionQueue.shared.addFileToQueue(url: url)
                }
            }
        }
    }
}

/// The terracotta disc: a dot to record, a square to stop, a spinner while busy.
private struct RecordButtonFace: View {
    let isRecording: Bool
    let isBusy: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        ZStack {
            Circle()
                .fill(hovered && isEnabled ? STheme.accentPressed : STheme.accent)
            if isBusy {
                Spinner()
            } else if isRecording {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(STheme.onAccent)
                    .frame(width: 22, height: 22)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Circle()
                    .fill(STheme.onAccent)
                    .frame(width: 20, height: 20)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: 72, height: 72)
        .padding(5)
        .background(Circle().fill(STheme.accentSoft))
        .padding(5)
        .background(Circle().fill(STheme.windowBg).shadow(color: STheme.accent.opacity(0.3), radius: 12, y: 10))
        .opacity(isEnabled ? 1 : 0.55)
        .contentShape(Circle())
        .onHover { hovered = $0 }
    }
}

private struct Spinner: View {
    @State private var spinning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.7)
            .stroke(STheme.onAccent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .frame(width: 24, height: 24)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { spinning = true }
            }
    }
}

/// A beige half-pill tucked under the record button.
private struct ControlSegment<Content: View>: View {
    let edge: HorizontalEdge
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovered = false

    /// How far the segment slides under the record button, as in the design.
    private static var overlap: CGFloat { 36 }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                content()
            }
            .scaledFont(size: 11, weight: .semibold)
            .foregroundColor(STheme.textSecondary)
            .lineLimit(1)
            .frame(minWidth: 72, minHeight: 60)
            .padding(.horizontal, 6)
            .padding(edge == .leading ? .trailing : .leading, Self.overlap)
            .background(shape.fill(hovered ? STheme.border : STheme.fill))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .padding(edge == .leading ? .trailing : .leading, -Self.overlap)
    }

    private var shape: UnevenRoundedRectangle {
        edge == .leading
            ? UnevenRoundedRectangle(topLeadingRadius: 30, bottomLeadingRadius: 30, style: .continuous)
            : UnevenRoundedRectangle(bottomTrailingRadius: 30, topTrailingRadius: 30, style: .continuous)
    }
}

/// An error just above the control, with Retry when the model failed to load.
/// The live transcript card above the record button: the newest four lines, a new line sliding
/// the others up.
private struct HomeLiveText: View {
    let confirmed: String
    let volatile: String
    let duration: TimeInterval
    /// Whether words will come in: without a streaming engine the card is just the timer.
    let streams: Bool

    private var hasWords: Bool { !confirmed.isEmpty || !volatile.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(Color.red).frame(width: 7, height: 7)
                Text(verbatim: Self.clock(duration))
                    .scaledFont(size: 12, weight: .semibold)
                    .monospacedDigit()
                    .foregroundColor(STheme.textSecondary)
                if streams && !hasWords {
                    Text("Listening…")
                        .scaledFont(size: 12)
                        .foregroundColor(STheme.hint)
                }
            }
            if hasWords {
                LiveCaptionText(confirmed: confirmed, volatile: volatile,
                                fontSize: 15, lines: 4, settledColor: STheme.textBright)
            }
        }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .frame(maxWidth: 560)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(STheme.cardBg))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(STheme.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// "0:42", "12:05", "1:02:09".
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

private struct ControlNotice: View {
    let text: String
    let retry: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .scaledFont(size: 12)
                .foregroundColor(STheme.warn)
            Text(text)
                .scaledFont(size: 13)
                .foregroundColor(STheme.textBright)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let retry {
                Button("Retry", action: retry)
                    .buttonStyle(.sSecondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(maxWidth: 520)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(STheme.warnBg))
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(STheme.windowBg))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(STheme.warnBorder, lineWidth: 1))
        .fixedSize(horizontal: false, vertical: true)
    }
}
