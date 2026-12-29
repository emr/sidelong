import Foundation

/// When the workspace moves to another computer, and what moves with it. Nothing here talks to a device.
///
/// Three things move it: a keyboard or mouse that's switched to another computer, a monitor that's switched to another
/// input (with its own buttons too), and a computer's button in Sidelong. Each moves everything: the shared monitors, and
/// every keyboard and mouse that software can switch. The last one wins.
struct WorkspaceRules {
    /// What has to happen for the workspace to be at `to`.
    struct Move: Equatable {
        struct Send: Equatable { let computer: ComputerID, device: String, host: Int }
        let to: ComputerID
        var send: [Send] = []
    }

    /// Where the workspace is; nil until a monitor tells, or while it shows something else.
    private(set) var current: ComputerID?
    /// Every keyboard and mouse ever seen, which the config keeps.
    var known: [WorkspaceConfig.Device]
    /// What's connected where right now.
    private(set) var here: [ComputerID: [InputDevice]] = [:]
    /// Computers that answer. A device sent to one that's off would be lost until its button is pressed.
    var online: Set<ComputerID> = [.mac]
    private var movedAt = Date.distantPast
    /// Computers that were off when the workspace last moved, so nothing could be sent from or to them. When one is back soon after,
    /// what it missed is sent with its first list.
    private var missed: Set<ComputerID> = []
    /// The monitors that have shown the computer that the workspace moved to.
    private var arrived: Set<String> = []
    /// This Mac slept, and an agent may have moved the workspace meanwhile: the next report of a monitor only tells where.
    private var isUnsure = false
    /// Devices on their way, by their id in `known`: their arrival isn't the user's doing.
    private var sent: [UUID: (to: ComputerID, at: Date)] = [:]
    /// Those that arrived where they were sent after the workspace had moved on, until they can be sent after it.
    private var astray: [UUID: ComputerID] = [:]
    /// Devices that arrived while the computer they came from still lists them: Bluetooth takes seconds to notice that one
    /// left. Either it was switched, or there are two of the same model. The new one's id, and the one it may be.
    private var doubles: [UUID: (original: UUID, at: Date)] = [:]

    /// Receivers that were plugged in or pulled out within the last few seconds.
    private var plugged: [(receiver: InputDevice, isIn: Bool, computer: ComputerID, at: Date)] = []

    /// Arrivals that didn't count yet, because the old computer still lists the device and the new one only just woke up.
    private var late: [UUID: (to: ComputerID, at: Date)] = [:]

    /// A monitor takes this long to switch and to report it. A device takes as long to arrive.
    static let settling: TimeInterval = 5

    init(known: [WorkspaceConfig.Device] = []) { self.known = known }

    /// This Mac woke up.
    mutating func wokeUp() { isUnsure = true }

    /// A computer's list of keyboards and mice changed. `settling`: it just started, woke up or connected, so what's new
    /// in the list may have been there all along. A device that was on another computer did move, though: switching a mouse to
    /// a computer is a way to wake it up. Unless that one went offline: then it can be one PC that started its other system.
    /// `visited`: devices that came to that computer and left again while this Mac was asleep or out of reach.
    mutating func devices(_ list: [InputDevice], on computer: ComputerID, settling: Bool, visited: [InputDevice] = [], now: Date) -> Move? {
        for v in visited {
            // One that stays there only woke up.
            guard !known.contains(where: { $0.device.isSame(as: v) && $0.place == computer }),
                  let i = known.firstIndex(where: { $0.device.isSame(as: v) }) else { continue }
            let back = known[i].place
            // It came back: that's what woke this Mac up, or it's about to be seen.
            guard here[back]?.contains(where: { $0.isSame(as: v) }) ?? false else {
                known[i].place = computer
                continue
            }
            _ = devices(list, on: computer, settling: true, now: now)
            return move(to: back, now: now, again: true)
        }
        let before = here[computer] ?? []
        // Those that were on it before this list, and so before the move it missed.
        let stayed = missed.contains(computer) ? Set(known.filter { $0.place == computer }.map(\.id)) : nil
        missed.remove(computer)
        here[computer] = list
        var followed: ComputerID?
        for gone in before where !list.contains(where: { $0.id == gone.id }) {
            followed = (gone.isReceiver == true ? pulledOut(gone, computer, settling: settling, now: now) : left(gone, computer, now: now)) ?? followed
        }
        var arrived = false
        var taken = Set<UUID>()
        var after: [Move.Send] = []
        for d in list {
            let isNew = !before.contains { $0.id == d.id }
            let from = d.isReceiver == true && isNew && !settling ? change(d, isIn: true, computer, now: now) : nil
            let isBack = from == computer, isSwitched = from != nil && !isBack
            let i: Int
            if let found = match(d, on: computer, except: taken) {
                i = isSwitched ? merge(found, from: from!) : found
                // Someone plugged a receiver in elsewhere, and there it stays.
                if d.isReceiver == true, isNew, !isSwitched, !known[i].isSwitchedReceiver, known[i].place != computer {
                    (known[i].place, known[i].channels) = (computer, [:])
                }
                arrived = arrived || isSwitched
                // It only moved when it was elsewhere before: one that reconnects to the same computer just woke up.
                let old = known[i].place
                // What a computer lists when it wakes up can be from before. And a receiver that drops out for a moment is another one,
                // when the other computer has one like it.
                let isStale = (settling || isBack) && here[old]?.contains { $0.isSame(as: d) } ?? false
                if isNew, old != computer, isStale { late[known[i].id] = (computer, now) }
                if isNew, old != computer, !isStale {
                    let way = sent[known[i].id]
                    // One that couldn't get through comes back to where it was.
                    let isExpected = way.map { now.timeIntervalSince($0.at) < ($0.to == computer ? 30 : Self.settling) } ?? false
                    // The user switched back while it was on its way.
                    astray[known[i].id] = isExpected && way?.to == computer && current != nil && current != computer ? computer : nil
                    arrived = arrived || !isExpected && (!settling || current != nil && (computer == .mac || online.contains(old)))
                    (known[i].place, late[known[i].id]) = (computer, nil)
                }
                if isNew { sent[known[i].id] = nil }
            } else if d.isReceiver == true {
                // It only moved here if the other computer lost one just before, or will just after.
                i = known.count
                known.append(.init(device: d, place: computer))
                arrived = arrived || isSwitched
            } else {
                i = known.count
                known.append(.init(device: d, place: computer))
                // Two that this computer lists at once are two, unless it's one keyboard that just got its cable.
                if let original = known.dropLast().first(where: {
                    ($0.place != computer || $0.device.bus != d.bus && $0.device.kind == d.kind) && $0.device.isSame(as: d)
                }) { doubles[known[i].id] = (original.id, now) }
                arrived = arrived || isNew && !settling
            }
            taken.insert(known[i].id)
            if known[i].device.unit == nil || d.unit != nil { known[i].device = d }
            if d.canMove || known[i].channels[computer] == nil { known[i].channels[computer] = .some(d.canMove ? d.host : nil) }
            // It may only tell its channel later.
            if astray[known[i].id] == computer, let current, online.contains(current), let s = send(d, from: computer, to: current, now: now) {
                astray[known[i].id] = nil
                after.append(s)
            }
        }
        findLate()
        if arrived { return move(to: computer, now: now) }
        if current != nil, let followed, let move = move(to: followed, now: now) { return move }
        if let stayed, now.timeIntervalSince(movedAt) < 180 { after += catchUp(computer, list, stayed: stayed, now: now) }
        return after.isEmpty ? nil : current.map { Move(to: $0, send: after) }
    }

    /// What a computer that was off at the last move missed: if the workspace went to it, what the others have, and else what it has
    /// had since before, not what the user switched to it by hand.
    private mutating func catchUp(_ computer: ComputerID, _ list: [InputDevice], stayed: Set<UUID>, now: Date) -> [Move.Send] {
        guard let current, online.contains(current) else { return [] }
        guard computer != current else {
            return here.sorted { $0.key.raw < $1.key.raw }.filter { $0.key != computer && online.contains($0.key) }
                .flatMap { place, list in list.compactMap { send($0, from: place, to: computer, now: now) } }
        }
        return list.filter { d in known.contains { stayed.contains($0.id) && $0.device.isSame(as: d) } }
            .compactMap { send($0, from: computer, to: current, now: now) }
    }

    /// A device arrived on this Mac, but that didn't count, because the computer it came from went on listing it. Now it doesn't any more,
    /// so the device is here. That's too long ago to move anything. This Mac's own list can be trusted, another one may be old.
    private mutating func findLate() {
        let away = away
        for i in known.indices where late[known[i].id]?.to == .mac && away.contains(known[i].id) {
            guard here[.mac]?.contains(where: known[i].device.isSame) ?? false else { continue }
            (known[i].place, late[known[i].id]) = (.mac, nil)
        }
    }

    /// Which of the known devices this is: the one with its number (some makers give every receiver the same), else the one that this
    /// computer called the same (a Magic Keyboard and a Magic Mouse look alike by name), else one that was on this computer, else
    /// one that isn't connected anywhere now. Last a receiver that moves, because a computer that sleeps can't tell that it's gone.
    private func match(_ d: InputDevice, on computer: ComputerID, except taken: Set<UUID>) -> Int? {
        func isModel(_ i: Int) -> Bool { (known[i].device.vendor, known[i].device.product) == (d.vendor, d.product) }
        let alike = known.indices.filter { !taken.contains(known[$0].id) && known[$0].device.isSame(as: d) }
        let all = alike.filter(isModel) + alike.filter { !isModel($0) }
        return all.first { d.unit != nil && d.isReceiver != true && known[$0].device.unit == d.unit }
            ?? all.first { known[$0].place == computer && known[$0].device.id == d.id }
            ?? all.first { i in known[i].place == computer && !(here[computer] ?? []).contains { $0.id == known[i].device.id } }
            ?? all.first { [away] in known[$0].place != computer && away.contains(known[$0].id) }
            ?? all.first { known[$0].place != computer && known[$0].isSwitchedReceiver }
    }

    /// A receiver can be known twice, on both computers, when the first one slept as it left. Now it's clear that they are one. The
    /// answer is its new index.
    private mutating func merge(_ i: Int, from computer: ComputerID) -> Int {
        let k = known[i], away = self.away
        guard k.place != computer, let other = known.firstIndex(where: {
            $0.place == computer && $0.device.isSame(as: k.device) && away.contains($0.id)
        }) else { return i }
        known[i].channels.merge(known[other].channels) { mine, _ in mine }
        known[i].keysCount = k.keysCount || known[other].keysCount
        known.remove(at: other)
        return other < i ? i - 1 : i
    }

    /// If it's on another computer already, that's where it went: the answer, when that's news. If its double arrived
    /// elsewhere just before, it was one device that moved.
    private mutating func left(_ d: InputDevice, _ computer: ComputerID, now: Date) -> ComputerID? {
        if let i = known.firstIndex(where: { $0.place == computer && late[$0.id] != nil && $0.device.isSame(as: d) }),
           let arrival = late[known[i].id], now.timeIntervalSince(arrival.at) < 30,
           here[arrival.to]?.contains(where: { $0.isSame(as: d) }) ?? false {
            late[known[i].id] = nil
            known[i].place = arrival.to
            return arrival.to
        }
        guard let double = doubles.first(where: { _, x in
            now.timeIntervalSince(x.at) < 30 && known.contains { $0.id == x.original && $0.place == computer && $0.device.isSame(as: d) }
        }), let place = unite(double.key) else { return nil }
        // Its arrival didn't count if that computer had just woken up. Unless the workspace moved since.
        return double.value.at >= movedAt ? place : nil
    }

    /// A device and its double were one, which moved. The answer is where to.
    private mutating func unite(_ double: UUID) -> ComputerID? {
        guard let original = doubles.removeValue(forKey: double)?.original, let new = known.firstIndex(where: { $0.id == double }) else { return nil }
        let moved = known.remove(at: new)
        guard let i = known.firstIndex(where: { $0.id == original }) else { return nil }
        known[i].place = moved.place
        known[i].channels.merge(moved.channels) { _, new in new }
        if moved.device.unit != nil { known[i].device = moved.device }
        return moved.place
    }

    /// A receiver was pulled out. The answer is where it's plugged in now, when it had just arrived there.
    private mutating func pulledOut(_ d: InputDevice, _ computer: ComputerID, settling: Bool, now: Date) -> ComputerID? {
        guard !settling, let to = change(d, isIn: false, computer, now: now), to != computer else { return nil }
        // It was taken for another one there.
        let there = known.last { $0.place == to && $0.device.isSame(as: d) }
        guard let i = known.firstIndex(where: { $0.place == computer && $0.device.isSame(as: d) }) else { return to }
        (known[i].place, known[i].channels[to]) = (to, .some(nil))
        if let there {
            (known[i].device, known[i].keysCount) = (there.device, known[i].keysCount || there.keysCount)
            known.removeAll { $0.id == there.id }
        }
        return to
    }

    /// A receiver that leaves one computer and comes to another at once is on a USB switch: the answer is the other computer. From
    /// then on it counts like any device. If the answer is the same computer, it only dropped out for a moment.
    private mutating func change(_ d: InputDevice, isIn: Bool, _ computer: ComputerID, now: Date) -> ComputerID? {
        plugged.removeAll { now.timeIntervalSince($0.at) > Self.settling }
        let others = plugged.indices.filter { plugged[$0].isIn != isIn && plugged[$0].receiver.isSame(as: d) }
        if let i = others.first(where: { plugged[$0].computer == computer }) ?? others.first { return plugged.remove(at: i).computer }
        plugged.append((d, isIn, computer, now))
        return nil
    }

    /// A shared monitor now shows this computer (nil: none of them).
    mutating func monitorShows(_ computer: ComputerID?, on monitor: String? = nil, now: Date) -> Move? {
        // It still tells the old input for a moment after a switch.
        if computer != current, now.timeIntervalSince(movedAt) < Self.settling { return nil }
        guard let computer else { return nil }
        // The first report only tells where the workspace is.
        guard current != nil, !isUnsure else {
            current = computer
            isUnsure = false
            return nil
        }
        let next = move(to: computer, now: now)
        if let monitor { arrived.insert(monitor) }      // it's there already, and only tells what changes
        return next
    }

    /// Any computer read this from a monitor, whether it's news or not.
    mutating func saw(_ computer: ComputerID, on monitor: String) { if computer == current { arrived.insert(monitor) } }

    /// Whether a computer's first answer after it was away only shows that it missed the last move. A Mac that can't switch
    /// the monitor by itself needs it for that, so it has to be asked now. Not when the move is long ago: then the user has
    /// chosen that computer with the monitor's own buttons.
    func missedMove(_ computer: ComputerID?, on monitor: String, awaySince: Date, now: Date) -> Bool {
        // An agent that went to sleep is only noticed after a while.
        computer != nil && computer != current && isOnItsWay(monitor, now: now) && movedAt > awaySince.addingTimeInterval(-20)
    }

    /// Whether the last move is recent, and this monitor hasn't shown its computer since: it didn't get the switch. Later the user
    /// may have chosen another computer with the monitor's own buttons.
    func isOnItsWay(_ monitor: String, now: Date) -> Bool {
        current != nil && !isUnsure && !arrived.contains(monitor) && now.timeIntervalSince(movedAt) < 60
    }

    /// A key was pressed on a keyboard. Only counts when the user chose so.
    mutating func key(on computer: ComputerID, device: String, now: Date) -> Move? {
        guard current != computer, now.timeIntervalSince(movedAt) > 1, let d = here[computer]?.first(where: { $0.id == device }),
              known.contains(where: { $0.keysCount && $0.device.isSame(as: d) }) else { return nil }
        return move(to: computer, now: now)
    }

    /// The user pressed a computer's button, or something above decided it.
    mutating func move(to computer: ComputerID, now: Date, again: Bool = false) -> Move? {
        guard computer != current || again else { return nil }
        current = computer
        isUnsure = false
        movedAt = now
        arrived = []
        astray = [:]
        var move = Move(to: computer)
        missed = Set(here.keys).union(known.map(\.place)).union([computer]).subtracting(online)
        guard online.contains(computer) else { return move }
        for (place, list) in here.sorted(by: { $0.key.raw < $1.key.raw }) where place != computer && online.contains(place) {
            move.send += list.compactMap { send($0, from: place, to: computer, now: now) }
        }
        return move
    }

    private mutating func send(_ d: InputDevice, from place: ComputerID, to computer: ComputerID, now: Date) -> Move.Send? {
        guard d.canMove, let i = known.firstIndex(where: { $0.device.isSame(as: d) }), let host = known[i].channel(on: computer),
              host != d.host else { return nil }
        sent[known[i].id] = (computer, now)
        return .init(computer: place, device: d.id, host: host)
    }

    /// A device couldn't be sent. If it turns up there later, the user switched it.
    mutating func stayed(_ device: String, on computer: ComputerID) {
        guard let d = here[computer]?.first(where: { $0.id == device }) else { return }
        for k in known where k.device.isSame(as: d) { sent[k.id] = nil }
    }

    /// A computer went away: what was connected to it isn't there to be sent. One that sleeps couldn't tell that a USB switch had taken
    /// something elsewhere just before.
    mutating func offline(_ computer: ComputerID, now: Date) {
        online.remove(computer)
        here[computer] = nil
        for (id, x) in doubles where now.timeIntervalSince(x.at) < 30 && known.contains(where: { $0.id == x.original && $0.place == computer }) {
            _ = unite(id)
        }
    }

    /// Devices the user moves between computers that are still on another one than the workspace, once those that can
    /// follow had time to.
    func leftBehind(now: Date) -> [(device: InputDevice, place: ComputerID)] {
        guard let current, now.timeIntervalSince(movedAt) > Self.settling else { return [] }
        return known.filter { $0.place != current && $0.channels.keys.contains(current) && $0.device.tells != true }
            .filter { k in here[k.place]?.contains { k.device.isSame(as: $0) } ?? false }
            .map { ($0.device, $0.place) }
    }

    /// Known devices that no computer lists now: switched off, asleep, or on a computer that's off.
    var away: Set<UUID> {
        Set(known.filter { k in
            let list = here[k.place] ?? [], others = known.filter { $0.place == k.place && $0.id != k.id }
            return !list.contains { d in d.id == k.device.id || d.isSame(as: k.device) && !others.contains { $0.device.id == d.id } }
        }.map(\.id))
    }

    /// Easy-Switch devices that can't follow yet, because they've never been on one of the computers.
    func toLearn(_ computers: [ComputerID]) -> [(device: InputDevice, missing: ComputerID)] {
        known.filter(\.device.canMove).flatMap { k in
            computers.filter { k.channel(on: $0) == nil }.map { (k.device, $0) }
        }
    }
}
