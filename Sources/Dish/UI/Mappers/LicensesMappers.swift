// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import SwiftUI

/// One block of the third-party notice as the page draws it.
enum LicenseBlock: Equatable {
    case heading(level: Int, text: AttributedString)
    case paragraph(AttributedString)
    /// A licence's verbatim text, kept as written.
    case code(String)
    case row(cells: [AttributedString], header: Bool)
    case rule
}

struct LicenseBlockItem: Equatable, Identifiable {
    let id: Int
    let block: LicenseBlock
}

enum LicensesPageState: Equatable {
    /// The build carries no notice to show.
    case missing(title: String, body: String)
    case notice(blocks: [LicenseBlockItem], footer: String)
}

func licensesPageState(notice: String?, appVersion: String, words: L10n = .app) -> LicensesPageState {
    guard let notice, !notice.isEmpty else {
        return .missing(title: words.noLicenseManifest, body: words.licenseManifestUnreadable)
    }
    let items = licenseBlocks(notice).enumerated().map { LicenseBlockItem(id: $0.offset, block: $0.element) }
    return .notice(blocks: items, footer: words.aboutLine(appVersion))
}

/// The notice's Markdown as blocks: headings, paragraphs, fenced licence
/// texts, table rows and rules. Inline links and emphasis stay live.
func licenseBlocks(_ markdown: String) -> [LicenseBlock] {
    var blocks: [LicenseBlock] = []
    for (index, section) in splitOnThematicBreaks(markdown).enumerated() {
        if index > 0 {
            blocks.append(.rule)
        }
        blocks.append(contentsOf: parseMarkdownSection(section))
    }
    return blocks
}

/// Splits on standalone thematic-break lines (`---`, `***`, `___`) outside fenced
/// code blocks, since `AttributedString(markdown:)` drops zero-width rule nodes.
private func splitOnThematicBreaks(_ markdown: String) -> [String] {
    let lines = markdown
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
        .split(separator: "\n", omittingEmptySubsequences: false)
    var sections: [String] = []
    var current: [Substring] = []
    var fence: String?
    for line in lines {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if let active = fence {
            if trimmed.hasPrefix(active) {
                fence = nil
            }
        } else if let opened = fenceMarker(trimmed) {
            fence = opened
        } else if isThematicBreak(trimmed, afterBlank: current.last?.trimmingCharacters(in: .whitespaces).isEmpty ?? true) {
            sections.append(current.joined(separator: "\n"))
            current = []
            continue
        }
        current.append(line)
    }
    return sections + [current.joined(separator: "\n")]
}

private func fenceMarker(_ trimmed: String) -> String? {
    trimmed.hasPrefix("```") ? "```" : (trimmed.hasPrefix("~~~") ? "~~~" : nil)
}

private func isThematicBreak(_ trimmed: String, afterBlank: Bool) -> Bool {
    trimmed.wholeMatch(of: #/^([-*_])(?:\s*\1){2,}$/#) != nil && (trimmed.first != "-" || afterBlank)
}

private func parseMarkdownSection(_ markdown: String) -> [LicenseBlock] {
    let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
    guard let attributed = try? AttributedString(markdown: markdown, options: options) else {
        return [.paragraph(AttributedString(trimmed))]
    }
    var blocks: [LicenseBlock] = []
    var rowId: Int?
    var rowHeader = false
    var cells: [AttributedString] = []
    func flush() {
        guard rowId != nil else { return }
        blocks.append(.row(cells: cells, header: rowHeader))
        rowId = nil
        cells = []
    }
    for (intent, range) in attributed.runs[\.presentationIntent] {
        let slice = AttributedString(attributed[range])
        guard let intent, let cell = tableCell(in: intent) else {
            flush()
            blocks.append(licenseBlock(for: intent?.components.first?.kind, text: slice))
            continue
        }
        if rowId != cell.rowId {
            flush()
            rowId = cell.rowId
            rowHeader = cell.header
        }
        while cells.count <= cell.col {
            cells.append(AttributedString())
        }
        cells[cell.col].append(slice)
    }
    flush()
    return blocks
}

private func tableCell(in intent: PresentationIntent) -> (rowId: Int, col: Int, header: Bool)? {
    var col: Int?
    var row: (Int, Bool)?
    for part in intent.components {
        switch part.kind {
        case let .tableCell(index): col = index
        case .tableHeaderRow: row = (part.identity, true)
        case .tableRow: row = (part.identity, false)
        default: break
        }
    }
    guard let col, let row else { return nil }
    return (row.0, col, row.1)
}

private func licenseBlock(for kind: PresentationIntent.Kind?, text: AttributedString) -> LicenseBlock {
    switch kind {
    case let .header(level):
        return .heading(level: level, text: text)
    case .codeBlock:
        let raw = String(text.characters)
        return .code(raw.hasSuffix("\n") ? String(raw.dropLast()) : raw)
    case .thematicBreak:
        return .rule
    default:
        return .paragraph(text)
    }
}

/// Links, code spans and emphasis, the text itself as written when the
/// line is not Markdown after all.
func inlineMarkdown(_ text: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
}

// MARK: - Type

/// A top-level heading reads as a title, a deeper one as body text.
func licenseHeadingRole(_ level: Int) -> DishTypeRole {
    level <= 1 ? .title : .body
}

/// A table's header row stands out from its cells.
func licenseCellRole(header: Bool) -> DishTypeRole {
    header ? .body : .caption
}

func licenseCellColor(header: Bool) -> Color {
    header ? DishTheme.onSurface : DishTheme.muted
}
