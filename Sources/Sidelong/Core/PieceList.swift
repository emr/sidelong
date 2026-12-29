import SwiftUI

/// What an agent did, the latest first. A tap on what's left shows it all.
struct PieceList: View {
    let pieces: [WorkPiece]
    let now: Date
    var showsAgo = true
    @State private var showsAll = false

    var body: some View {
        let shown = showsAll ? pieces : pieces.shortened(to: 4)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(shown) { PieceRow(piece: $0, ago: showsAgo ? PieceRow.ago($0, now: now) : nil) }
            if shown.count < pieces.count {
                MoreButton(count: pieces.count - shown.count) { showsAll = true }
            }
        }
    }
}

extension Array {
    /// Its first ones, and the rest behind a button. One more takes no more room than that button, so then it's all of them.
    func shortened(to most: Int) -> [Element] { count > most + 1 ? Array(prefix(most)) : self }
}

/// A piece of work, on a bar that's longer the longer it took: what it was, what the agent said at the end, and how long it
/// worked and waited.
struct PieceRow: View {
    let piece: WorkPiece
    let ago: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(piece.end == nil ? Theme.running : Theme.ran).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(piece.title ?? "Other work").font(.system(size: 15, weight: .semibold)).lineLimit(2)
                if let said = piece.said { Text(said).foregroundStyle(Theme.secondary).lineLimit(3) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                Text(time: Fmt.duration(piece.worked)).font(.system(size: 15, weight: .semibold))
                if let ago { Text(time: ago).foregroundStyle(Theme.secondary) }
                WaitedLabel(time: piece.waited)
            }
            .monospacedDigit().lineLimit(1).fixedSize()
        }
        .font(.system(size: 14))
        .frame(minHeight: min(36 + piece.worked / 180, 96), alignment: .top).fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    /// When it ended; nil while it goes on.
    static func ago(_ piece: WorkPiece, now: Date) -> String? {
        guard let end = piece.end else { return nil }
        let days = WorkDay.ago(end, WorkDay.starts(now: now))
        return days == 0 ? now.timeIntervalSince(end) < 60 ? "now" : "\(Fmt.ago(end, now: now)) ago" : WorkDay.name(days)
    }
}

/// How long the user was waited for. Not in yellow, because that's over.
struct WaitedLabel: View {
    let time: TimeInterval

    var body: some View {
        if time >= 60 {
            HStack(spacing: 3) { Image(systemName: "hand.raised.fill").imageScale(.small); Text(Fmt.duration(time)).monospacedDigit() }
                .foregroundStyle(Theme.secondary).fixedSize()
                .accessibilityElement(children: .ignore).accessibilityLabel("Waited \(Fmt.spoken(Fmt.duration(time))) for you")
        }
    }
}

/// What an agent did before, on its opened card or row.
struct EarlierWork: View {
    let lane: WorkLane?
    let now: Date
    /// The card or row itself tells of the last piece, and what the agent said at the end.
    var isLastTold = true
    /// Titles of what else is listed there, without a need to tell it twice.
    var besides: Set<String> = []

    var body: some View {
        let pieces = (lane?.pieces(now: now) ?? []).filter { p in !(p.title.map(besides.contains) ?? false) }.enumerated().map { i, piece in
            var piece = piece
            if i == 0, isLastTold { piece.said = nil }
            return piece
        }
        if pieces.count > (isLastTold ? 1 : 0) || pieces.contains(where: { $0.waited >= 60 }) {
            VStack(alignment: .leading, spacing: 16) {
                Rectangle().fill(Theme.control).frame(height: 1)
                PieceList(pieces: pieces, now: now)
            }
        }
    }
}

private struct LanesKey: EnvironmentKey { static var defaultValue: [String: WorkLane] { [:] } }

extension EnvironmentValues {
    /// The lanes of everything on the pile, by id, for the cards that show an agent's earlier work.
    var lanes: [String: WorkLane] {
        get { self[LanesKey.self] }
        set { self[LanesKey.self] = newValue }
    }
}
