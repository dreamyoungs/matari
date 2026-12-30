import SwiftUI

struct MenuBarLabelView: View {
    let snapshot: UsageSnapshot
    let antigravityQuota: AntigravityQuota?
    let isLoading: Bool
    let now: Date

    private var codexText: String {
        switch UsagePresentation.make(snapshot: snapshot, isLoading: isLoading, now: now).menuBarIndicator {
        case .loading: return "…"
        case let .percentages(values): return percentText(values.min())
        case .unavailable: return "–"
        case .error: return "!"
        }
    }

    private var geminiText: String {
        percentText(antigravityQuota?.menuBarPercent(bucketPrefix: "gemini-", now: now))
    }

    private var etcText: String {
        percentText(antigravityQuota?.menuBarPercent(bucketPrefix: "3p-", now: now))
    }

    private var accessibilityText: String {
        "MATARI · Codex \(codexText) · Antigravity Gemini \(geminiText) · Antigravity Claude와 GPT \(etcText)"
    }

    var body: some View {
        if let rendered {
            Image(nsImage: rendered)
                .accessibilityLabel(accessibilityText)
                .help(accessibilityText)
        } else {
            Text("\(codexText) / \(geminiText) / ETC \(etcText)")
                .accessibilityLabel(accessibilityText)
        }
    }

    // Present the complete label as one image in the native menu bar status item.
    private var rendered: NSImage? {
        let renderer = ImageRenderer(content:
            HStack(spacing: 5) {
                segment("CodexMenuIcon", codexText)
                Text("/")
                segment("AntigravityMenuIcon", geminiText)
                Text("/")
                segment("AntigravityMenuIcon", "ETC \(etcText)")
            }
            .font(.system(size: 13))
            .monospacedDigit()
            .foregroundStyle(.black)
            .padding(.horizontal, 1)
            .frame(height: 16)
            .fixedSize()
        )
        renderer.scale = 2
        let image = renderer.nsImage
        image?.isTemplate = true
        image?.accessibilityDescription = accessibilityText
        return image
    }

    private func segment(_ asset: String, _ value: String) -> some View {
        HStack(spacing: 3) {
            Image(asset)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
            Text(value)
        }
    }

    private func percentText(_ value: Int?) -> String {
        value.map { "\($0)%" } ?? "–"
    }
}
