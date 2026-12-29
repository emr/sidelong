import SwiftUI

/// The logo of what runs agents. Multica and Orca have their Mac app's icon.
struct PlatformLogo: View {
    let platform: AgentPlatform
    let size: CGFloat
    /// VoiceOver says the name, because nothing beside it does.
    var isNamed = false

    var body: some View {
        ZStack {
            switch platform {
            case .claudeProjects: logo(ToolLogo.claude, "cloud.fill")
            case .multica: icon(Self.multica, "person.2.fill")
            case .orca: icon(Self.orca, "bubble.left.and.bubble.right.fill")
            case .chatGPT: logo(ToolLogo.chatGPT, "bubble.left.fill")
            case .tool(let tool): ToolLogo(tool: tool, size: size)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore).accessibilityLabel(platform.name).accessibilityHidden(!isNamed)
    }

    @ViewBuilder private func logo(_ image: NSImage?, _ symbol: String) -> some View {
        if let image { Image(nsImage: image).resizable().scaledToFit() } else { Image(systemName: symbol).font(.system(size: size * 0.75)) }
    }

    /// Icons of apps have a margin.
    private func icon(_ image: NSImage?, _ symbol: String) -> some View { logo(image, symbol).padding(image == nil ? 0 : -size * 0.12) }

    private static let multica = appIcon(SessionWindow.multicaApp), orca = appIcon(SessionWindow.orcaApp)

    private static func appIcon(_ id: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }
}

extension PlatformStatus.Mark {
    var symbol: String {
        switch self {
        case .needsYou, .seen: "hand.raised.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .running, .background, .idle: "circle.fill"
        case .finished: "checkmark"
        case .queued: "clock"
        }
    }

    /// Of a chat. The others have the same mark as everywhere.
    var bubble: String? {
        switch self {
        case .needsYou, .seen, .failed, .background, .queued: nil
        case .running: "ellipsis.bubble.fill"
        case .finished: "checkmark.bubble.fill"
        case .idle: "bubble.left"
        }
    }

    var color: Color {
        switch self {
        case .needsYou: Theme.attention
        case .seen: Theme.attentionMark
        case .failed: Theme.warning
        case .running, .background: Theme.running
        case .finished: Theme.finished
        case .queued: Theme.secondary
        case .idle: Theme.ran
        }
    }

    /// Of text on `color`.
    var ink: Color {
        switch self {
        case .needsYou: Theme.attentionInk
        case .running, .background: Theme.runningInk
        case .seen, .failed, .finished: Theme.background
        case .queued, .idle: Theme.secondary
        }
    }

    /// For VoiceOver.
    var name: String {
        switch self {
        case .needsYou: "waiting for you"
        case .seen: "waiting for you, seen"
        case .failed: "failed"
        case .running: "working"
        case .background: "running a command"
        case .finished: "finished"
        case .queued: "queued"
        case .idle: "idle"
        }
    }

    /// For the menu bar's dropdown, which shows only text.
    var text: String {
        switch self { case .needsYou, .seen: "✋"; case .failed: "⚠"; case .running: "●"; case .background: "⌨"; case .queued: "○"; case .finished, .idle: "✓" }
    }
}

/// What a session does, as a mark that can be told by its shape too. One that works through a checklist has a ring that fills up.
struct MarkIcon: View {
    let mark: PlatformStatus.Mark
    var steps: RuntimeSession.Steps? = nil
    var isChat = false
    let size: CGFloat

    var body: some View {
        ZStack {
            if isChat, let bubble = mark.bubble {
                Image(systemName: bubble).font(.system(size: size * 0.95)).foregroundStyle(mark.color).fixedSize()
            } else {
                drawing
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mark.name + (steps.map { mark == .running ? ", \($0.done) of \($0.total) steps" : "" } ?? ""))
    }

    @ViewBuilder private var drawing: some View {
        switch mark {
        case .needsYou, .seen:
            let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous), isNew = mark == .needsYou
            if isNew { shape.fill(mark.color) }
            shape.strokeBorder(Theme.attentionMark, lineWidth: isNew ? 1 : 1.5)
            Image(systemName: mark.symbol).font(.system(size: size * 0.6)).foregroundStyle(isNew ? mark.ink : mark.color)
        case .running:
            if let steps {
                let line = size * 0.15, ring = Circle().inset(by: line / 2)
                ring.stroke(mark.color.opacity(0.28), lineWidth: line)
                ring.trim(from: 0, to: CGFloat(steps.done) / CGFloat(max(steps.total, 1))).stroke(mark.color, lineWidth: line).rotationEffect(.degrees(-90))
                Circle().fill(mark.color).frame(width: size * 0.47, height: size * 0.47)
            } else {
                Circle().fill(mark.color).frame(width: size * 0.8, height: size * 0.8)
            }
        case .background: Circle().inset(by: size * 0.1).strokeBorder(mark.color, lineWidth: size * 0.15)
        case .idle: Circle().fill(mark.color).frame(width: 7, height: 7)
        case .failed, .queued: Image(systemName: mark.symbol).font(.system(size: size * 0.85, weight: .semibold)).foregroundStyle(mark.color).fixedSize()
        case .finished: Image(systemName: mark.symbol).font(.system(size: size * 0.85, weight: .heavy)).foregroundStyle(mark.color).fixedSize()
        }
    }
}

/// How many there are of each mark, the most urgent first: a number only where there are several, unless it's a total.
struct MarkCounts: View {
    let count: (PlatformStatus.Mark) -> Int
    var steps: RuntimeSession.Steps? = nil
    var isChat = false
    var isTotal = false
    let size: CGFloat

    init(of group: PlatformStatus.Group, isChat: Bool = false, size: CGFloat) {
        (count, steps, self.isChat, self.size) = (group.count, group.steps, isChat, size)
    }

    init(of platform: PlatformStatus, size: CGFloat) { (count, isTotal, self.size) = (platform.count, true, size) }

    var body: some View {
        // The queue is worth a total only if nothing else goes on.
        let all = PlatformStatus.Mark.allCases.filter { $0 != .idle && count($0) > 0 }
        let marks = isTotal && all.count > 1 ? all.filter { $0 != .queued } : all
        HStack(spacing: size * (isTotal ? 0.6 : 0.35)) {
            ForEach(marks, id: \.self) { m in
                let n = count(m)
                HStack(spacing: size * 0.22) {
                    MarkIcon(mark: m, steps: m == .running ? steps : nil, isChat: isChat, size: size)
                    if n > 1 || isTotal { Text("\(n)").font(.system(size: isTotal ? size + 1 : size * 0.8, weight: .bold)).monospacedDigit() }
                }
                .accessibilityElement(children: .ignore).accessibilityLabel("\(n) \(m.name)")
            }
            if marks.isEmpty, !isTotal { MarkIcon(mark: .idle, isChat: isChat, size: size) }
        }
        .fixedSize()
    }
}

/// What a part of a card lies on. Where nothing goes on it has an outline, and is filled only while it's open.
struct Tile: View {
    var isFaint = false
    var isOpen = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PlatformCard.tileRadius, style: .continuous)
        ZStack {
            if isOpen { shape.fill(Theme.openTile) } else if !isFaint { shape.fill(Theme.tile) }
            if isFaint { shape.strokeBorder(Theme.control, lineWidth: 1) }
        }
    }
}

/// The name of a computer other than this Mac. Its system's logo tells which one, unless there are more like it. Claude
/// Projects are always in the cloud, so they don't say it.
struct MachineName: View {
    let host: RuntimeHost
    @ObservedObject var module: RuntimesModule
    /// Also this Mac's.
    var isAlways = false

    var body: some View {
        if isAlways || !host.isCurrent, host.id != ClaudeCloud.hostId {
            HostIcon(host: host)
            if !host.isCloud, module.machines.filter({ $0.os == host.os }).count > 1 { Text(host.shortName).font(.system(size: 13)).lineLimit(1) }
        }
    }
}

struct HostIcon: View {
    let host: RuntimeHost

    var body: some View {
        switch host.os {
        case .mac: SystemIcon(system: .mac, size: 13)
        case .windows: SystemIcon(system: .windows, size: 12)
        case .linux: SystemIcon(system: .linux, size: 14)
        case nil: Image(systemName: host.isCloud ? "cloud" : "desktopcomputer").imageScale(.small)
        }
    }
}

/// A project's icon or its first letter, or one of Orca's bots or worktrees.
struct GroupIcon: View {
    let group: PlatformStatus.Group
    let size: CGFloat

    var body: some View {
        ZStack {
            if let emoji = group.emoji {
                Text(emoji).font(.system(size: size * 0.8)).fixedSize()
            } else if group.items[0].session.isBot {
                Robot(size: size)
            } else {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(Theme.control)
                if group.items[0].session.platform == .orca {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: size * 0.5, weight: .semibold))
                } else {
                    Text(group.name.prefix(1).uppercased()).font(.system(size: size * 0.55, weight: .bold))
                }
            }
        }
        .frame(width: size, height: size).opacity(group.mark == .idle ? 0.5 : 1).accessibilityHidden(true)
    }
}

private struct Robot: View {
    let size: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Circle().frame(width: size * 0.16, height: size * 0.16)
            Rectangle().frame(width: size * 0.07, height: size * 0.1)
            HStack(spacing: size * 0.05) {
                Capsule().frame(width: size * 0.07, height: size * 0.24)
                RoundedRectangle(cornerRadius: size * 0.17, style: .continuous).frame(width: size * 0.7, height: size * 0.54)
                    .overlay { HStack(spacing: size * 0.15) { eye; eye } }
                Capsule().frame(width: size * 0.07, height: size * 0.24)
            }
        }
        .foregroundStyle(Theme.secondary).frame(width: size, height: size)
    }

    private var eye: some View { Capsule().fill(Theme.background).frame(width: size * 0.11, height: size * 0.2) }
}

/// An agent of a Multica team, in the color of what it does. On its lower edge is what else there is to say.
struct Avatar: View {
    let group: PlatformStatus.Group
    var size: CGFloat = 38

    var body: some View {
        let mark = group.mark, isIdle = mark == .idle || mark == .queued, runs = group.count(.running)
        let badge: String? = switch mark { case .needsYou, .seen, .failed, .finished: mark.symbol; default: nil }
        ZStack {
            if isIdle {
                Circle().strokeBorder(Theme.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: group.host.isOnline ? [] : [3, 3]))
            } else {
                Circle().fill(mark.color)
            }
            Text(Self.initials(group.name)).font(.system(size: size * 0.36, weight: .bold, design: .rounded)).foregroundStyle(mark.ink)
            if badge != nil || runs > 1 { Circle().frame(width: size * 0.5).position(x: size * 0.89, y: size * 0.89).blendMode(.destinationOut) }
        }
        .frame(width: size, height: size).compositingGroup()
        .overlay {
            ZStack {
                if let badge {
                    Image(systemName: badge).font(.system(size: size * 0.24, weight: .black)).foregroundStyle(mark == .needsYou ? Theme.attentionMark : mark.color)
                } else if runs > 1 {
                    Text("\(runs)").font(.system(size: size * 0.32, weight: .heavy)).monospacedDigit().foregroundStyle(Theme.ink)
                }
            }
            .position(x: size * 0.89, y: size * 0.89)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("\(group.name), \(mark.name)")
    }

    /// "Docs writer" is "DW", "Reviewer" is "Re".
    static func initials(_ name: String) -> String {
        let words = name.split { !$0.isLetter && !$0.isNumber }
        if words.count > 1 { return words.prefix(2).compactMap(\.first).map { $0.uppercased() }.joined() }
        return words.first.map { $0.prefix(1).uppercased() + $0.dropFirst().prefix(1) } ?? String(name.prefix(1))
    }
}
