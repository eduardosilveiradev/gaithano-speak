import SwiftUI
import SpeakCore

/// The ways to rewrite the selected text. Driven by keys alone, like every overlay card.
struct RewriteMenuCard: View {
    let rewrite: RewriteController

    private var highlighted: Int {
        if case let .choosing(row) = rewrite.state { return row }
        return 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: GS.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Rewrite").font(GS.Typeface.title).foregroundStyle(GS.Palette.text1)
                // The start of what was picked up, so a wrong selection is noticed before
                // it is rewritten rather than after.
                Text("“\(preview)”")
                    .font(GS.Typeface.caption)
                    .foregroundStyle(GS.Palette.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, GS.Space.s)

            VStack(spacing: 2) {
                ForEach(Array(rewrite.session.menu.enumerated()), id: \.element.id) { index, style in
                    row(style, index: index)
                }
                if rewrite.session.menu.isEmpty {
                    Text("No rewrites yet. Hold left ⌃⌥ and say what to change, or add a rewrite in Settings.")
                        .font(GS.Typeface.body)
                        .foregroundStyle(GS.Palette.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, GS.Space.s)
                }
            }

            HStack(spacing: GS.Space.l) {
                KeyHint(key: "hold ⌃⌥", action: "Say what to change")
                Spacer(minLength: 0)
                KeyHint(key: "esc", action: "Close")
            }
            .padding(.horizontal, GS.Space.s)
        }
        .padding(.vertical, GS.Space.l)
        .padding(.horizontal, GS.Space.s)
        .frame(width: 320)
    }

    private func row(_ style: RewriteStyle, index: Int) -> some View {
        let selected = index == highlighted
        return HStack(spacing: 10) {
            Keycap(key: "\(index + 1)")
            Text(style.name.isEmpty ? "Untitled" : style.name)
                .font(GS.Typeface.bodyMedium)
                .foregroundStyle(GS.Palette.text1)
                .lineLimit(1)
            Spacer(minLength: GS.Space.s)
            if selected {
                Image(systemName: "return")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(GS.Palette.text2)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, GS.Space.s)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: GS.Radius.inner, style: .continuous)
            .fill(selected ? GS.Palette.raise2 : .clear))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var preview: String {
        rewrite.session.selection.prefix(200).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// A finished rewrite that couldn't go straight in: the text can't be edited, or the
/// selection changed while the model was working.
struct RewriteResultCard: View {
    let rewrite: RewriteController

    var body: some View {
        VStack(alignment: .leading, spacing: GS.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(rewrite.session.styleName.isEmpty ? "Rewritten text" : rewrite.session.styleName)
                    .font(GS.Typeface.title)
                    .foregroundStyle(GS.Palette.text1)
                    .lineLimit(1)
                Text("Couldn’t replace the original. Copy or insert the new text.")
                    .font(GS.Typeface.caption)
                    .foregroundStyle(GS.Palette.text2)
            }
            // Plain, not Markdown: this is what will be pasted, marks and all.
            CappedScroll(maxHeight: 320) {
                Text(rewrite.session.result.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(GS.Typeface.answer)
                    .lineSpacing(3)
                    .foregroundStyle(GS.Palette.text1)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: GS.Space.l) {
                KeyHint(key: "⌘C", action: "Copy")
                KeyHint(key: "⌘↩", action: "Insert")
                Spacer(minLength: 0)
                KeyHint(key: "esc", action: "Close")
            }
        }
        .padding(GS.Space.l)
        .frame(width: 420)
    }
}
