import SwiftUI

/// Nur eine begrenzte Ansicht. Kopieren und Quelltext verwenden immer den vollständigen Text.
struct ShelfTable {
    var rows: [[String]] = []
    var clipped = false
    var malformed = false

    init(_ text: String, tsv: Bool = false) {
        let bytes = text.utf8.dropFirst(text.hasPrefix("\u{feff}") ? 3 : 0)
        var quoted = false, commas = 0, semis = 0
        for byte in bytes {
            if byte == 34 { quoted.toggle() }
            if quoted { continue }
            if byte == 10 || byte == 13 { break }
            if byte == 44 { commas += 1 }
            if byte == 59 { semis += 1 }
        }
        let separator: UInt8 = tsv ? 9 : semis > commas ? 59 : 44
        var row: [String] = [], field: [UInt8] = []
        var closing = false, cr = false, started = false
        quoted = false
        func cell() {
            if row.count < 24 { row.append(String(decoding: field, as: UTF8.self)) }
            else { clipped = true }
            field.removeAll(keepingCapacity: true)
            closing = false
        }
        for byte in bytes {
            if cr && byte == 10 { cr = false; continue }
            if rows.count == 200 { clipped = true; break }
            cr = false; started = true
            if quoted {
                if byte == 34 { quoted = false; closing = true; continue }
            } else if closing && byte == 34 {
                quoted = true; closing = false
            } else if byte == 34 && field.isEmpty {
                quoted = true; continue
            } else if byte == separator {
                cell(); continue
            } else if byte == 10 || byte == 13 {
                cell(); rows.append(row); row = []; started = false; cr = byte == 13; continue
            } else if closing || byte == 34 { malformed = true; return }
            if field.count < 1024 { field.append(byte) } else { clipped = true }
        }
        if quoted { malformed = true; return }
        if started { cell(); rows.append(row) }
    }
}

struct ShelfGrid: View {
    let table: ShelfTable
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if table.clipped { Text("Partial table. See Source for all values.").foregroundStyle(AppTheme.textSecondary) }
            let count = table.rows.map(\.count).max() ?? 0
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(table.rows.indices, id: \.self) { i in
                    HStack(spacing: 0) {
                        ForEach(0..<count, id: \.self) { j in
                            let value = j < table.rows[i].count ? table.rows[i][j] : ""
                            Text(verbatim: value).lineLimit(3).help(value).textSelection(.enabled)
                                .frame(width: 120, alignment: .leading).padding(9)
                        }
                    }.fontWeight(i == 0 ? .semibold : .regular)
                        .background(i == 0 ? AppTheme.control : AppTheme.background)
                        .overlay(alignment: .bottom) { AppTheme.borderStrong.frame(height: 1) }
                }
            }.frame(width: CGFloat(count) * 138).clipShape(RoundedRectangle(cornerRadius: 7))
        }.padding(16).font(.system(size: 13).monospacedDigit())
    }
}

struct ShelfProse: View {
    let text: String
    let width: CGFloat
    let face: ShelfReading.Face
    let size: CGFloat
    private var point: CGFloat { size - (width < 380 ? 1 : 0) }
    private func inline(_ raw: String) -> Text {
        guard var value = MarkdownRenderCache.shared.inlineAttributed(for: raw) else { return Text(verbatim: raw) }
        value.link = nil
        return Text(value)
    }
    var body: some View {
        let blocks = MarkdownRenderCache.shared.blocks(for: text)
        VStack(alignment: .leading, spacing: point * 0.72) {
            ForEach(Array(blocks.prefix(TranscriptRenderLimits.maxMarkdownBlocks).enumerated()), id: \.offset) { i, block in
                element(block, first: i == 0)
            }
            if blocks.count > TranscriptRenderLimits.maxMarkdownBlocks { more }
        }
        .font(.system(size: point, design: face == .serif ? .serif : .default))
        .lineSpacing(point * 0.30).foregroundStyle(AppTheme.textPrimary).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, min(46, max(17, width * 0.06)))
        .padding(.top, width < 490 ? 22 : min(42, width * 0.053)).padding(.bottom, 50)
        .frame(maxWidth: 620).frame(maxWidth: .infinity)
        .environment(\.openURL, OpenURLAction { _ in .discarded })
    }
    private var more: some View {
        Text("Partial preview. See Source for the full document.").font(.system(size: 12)).foregroundStyle(AppTheme.textSecondary)
    }
    @ViewBuilder private func element(_ block: MarkdownBlock, first: Bool) -> some View {
        switch block {
        case .paragraph(let raw): inline(raw)
        case .heading(let level, let raw):
            let fontSize = level == 1 ? point * 1.6 : level == 2 ? point * 1.2 : point * 1.02
            inline(raw).font(.system(size: fontSize, weight: .bold, design: face == .plain ? .default : .serif))
                .tracking(-fontSize * 0.01).lineSpacing(0).foregroundStyle(AppTheme.textPrimary)
                .padding(.top, first ? 0 : 10).accessibilityAddTraits(.isHeader)
        case .list(let items, let ordered):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.prefix(TranscriptRenderLimits.maxListItems).enumerated()), id: \.offset) { i, raw in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Group { if ordered { Text(verbatim: "\(i + 1).") } else { Text(verbatim: "•") } }.foregroundStyle(AppTheme.textSecondary).fontWeight(.semibold)
                        inline(raw)
                    }
                }
                if items.count > TranscriptRenderLimits.maxListItems { more }
            }
        case .divider: AppTheme.borderStrong.frame(height: 1)
        case .quote(let raw): inline(raw).italic().padding(.leading, 14).foregroundStyle(AppTheme.textSecondary)
        case .codeFence(_, let raw):
            ScrollView(.horizontal) { Text(verbatim: raw).font(.system(size: max(12, point - 2), design: .monospaced)).padding(12) }
                .background(AppTheme.control, in: RoundedRectangle(cornerRadius: 7))
        case .table(let raw): TranscriptMarkdownView(text: raw)
        }
    }
}
