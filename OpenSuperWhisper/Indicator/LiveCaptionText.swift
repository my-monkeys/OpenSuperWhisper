import SwiftUI

/// A live transcript pinned to its newest lines: the settled words in `settledColor`, the words
/// the engine just added or rewrote in the accent. Once it fills `lines`, a new line slides the
/// others up and the one leaving fades at the top edge.
///
/// Its height is what its container sizes from (the notch window, for one), so the height itself
/// never animates: while the caption still grows, an animated height lagged the window and cut
/// the new line in half. Only when full, with the frame fixed at `lines`, does the text move.
struct LiveCaptionText: View {
    let confirmed: String
    let volatile: String
    var fontSize: CGFloat = 13
    var lines: Int = 3
    var settledColor: Color = .primary

    @Environment(\.textScaleFactor) private var scale
    /// The full text height, to know when it fills its lines.
    @State private var textHeight: CGFloat = 0

    var body: some View {
        let settled = Self.stableTail(confirmed)
        let separator = settled.isEmpty || volatile.isEmpty ? "" : " "
        let lineHeight = AgentLiveCaption.lineHeight(pointSize: fontSize * CGFloat(scale))
        let cap = lineHeight * CGFloat(lines)
        let isFull = textHeight >= cap - 1
        return (Text(settled).foregroundColor(settledColor)
            + Text(separator)
            + Text(volatile).foregroundColor(STheme.accent))
            .scaledFont(size: fontSize)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
            // The words swap in place (no cross-fade leaving a ghost of the old ones); only the
            // text's position moves.
            .contentTransition(.identity)
            .animation(isFull ? .smooth(duration: 0.3) : nil, value: settled + separator + volatile)
            .frame(maxHeight: cap, alignment: .bottom)
            .fixedSize(horizontal: false, vertical: true)
            .clipped()
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: isFull ? (lineHeight * 0.45).rounded() : 0)
                    Color.black
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Live transcription"))
            .accessibilityValue(Text(verbatim: settled + separator + volatile))
    }

    /// The end of a long take, cut from the front only in large steps. Line breaks run from the
    /// start of the text, so trimming a few characters on every word re-wrapped every line and
    /// the whole caption jumped each time; now the start moves once per `step` characters.
    static func stableTail(_ text: String, step: Int = 400) -> String {
        guard text.count > step * 2 else { return text }
        let drop = (text.count - step) / step * step
        let cut = text.dropFirst(drop)
        guard let space = cut.firstIndex(where: \.isWhitespace) else { return String(cut) }
        return String(cut[space...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
