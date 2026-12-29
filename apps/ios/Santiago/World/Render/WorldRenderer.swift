import CoreLocation
import Metal
import os
import QuartzCore
import simd

/// Draws the world, frame by frame, into the map's: first into pictures of its own (`prepare`, before the map draws), then
/// that picture into the map's pass (`compose`).
///
/// A frame: tiles handed over → parts choose → copies → solid, fading, decal, glass → the map's pass.
final class WorldRenderer {
    let gpu: WorldGPU, context: WorldContext
    private(set) var parts: [any WorldPart] = []
    /// Of each of `parts`: as the how manieth it was added, by which they are drawn.
    private var ranks: [Int] = [], added = 0
    private var waiting: [(rank: Int, part: any WorldPart, isFirst: Bool)] = []
    /// Parts that are not needed for the first picture: built in parallel right after first-picture parts finish.
    private var deferred: [(rank: Int, part: any WorldPart)] = []
    private var anchor = WorldAnchor()
    /// For films (`WorldAnchor.fixed`).
    var plane: Double? { get { anchor.fixed } set { anchor.fixed = newValue } }
    /// For these too: `WorldUniforms.forward`, and what was drawn last, with how far away all of it is.
    var forward: Float = 1, sink: Float = 0, bareCliffs: Float = 0
    var drawing: (picture: any MTLTexture, away: any MTLTexture)? { targets.map { ($0.picture, $0.away) } }
    private(set) var budget = Budget()
    private(set) var frame: WorldFrame?
    /// The map's of the last frame.
    private(set) var camera: MapCamera?
    /// How far the eye is lifted out of the way of the land, metres.
    var raised: Double { anchor.raised }
    private var last = 0.0
    private var compose: (any MTLRenderPipelineState)?
    /// The parts needed for the first picture (`compose`, land, houses) have their programs.
    var isFirstBuilt: Bool { compose != nil && firstBuilding == 0 && waiting.isEmpty }
    /// Every part has its programs, or was given up.
    var isBuilt: Bool { compose != nil && waiting.isEmpty && deferred.isEmpty && building == 0 }
    private var building = 0, firstBuilding = 0, isHurried = false
    private var targets: Targets?
    /// 0 while the flat map is seen, 1 once the world is all there is. (Set here only, and by tests.)
    var blend = 0.0 { didSet { context.isSeen = blend > 0 } }
    /// The share of the targets this frame is drawn into.
    private var part = SIMD2<Float>(1, 1)
    private var drawn = false
    /// Where this frame's `WorldUniforms` are.
    private var known = 0
    /// Heights are drawn differently from the frame before: markers go along.
    var heightsMoved: () -> Void = {}
    private var lastCarriers = 0
    /// Finer land has come under a map that stands still: its middle is no longer on it (`rest`).
    var middleMoved: () -> Void = {}
    private var restedAt = Double.nan
    private var lastHeights = SIMD2<Double>()
    /// The world covers the whole map (true), or the flat one is needed again (false): never called from within a frame.
    var covering: (Bool) -> Void = { _ in }
    private var covers = false
    /// The world's own names stand (true), or the flat map's are needed (false), over the world: never called from within a frame.
    var naming: (Bool) -> Void = { _ in }
    private var names = NameShift()
    /// Since when the flat map is asked for its names, and the seconds after which ours go though it has not drawn a frame with all of its tiles: without a network, or while
    /// it is moved, it may never do so, and both would be seen.
    private var askedForNames: Double?
    var returns = 0.5
    /// A part that writes names could not be built: the flat map's stay.
    private var isNameless = false
    private enum Told { case not, told, done }
    /// The map has been told of the last change, and has drawn since.
    private var told = Told.done
    /// Degrees of tilt the flat map is needed again below, and hidden above.
    private static let hides = 6.0 ... 8.0
    /// Frames the flat map has to come back in before the world fades.
    private var wait = 0
    /// The flat map has drawn all of itself since it was hidden: before that there would be nothing where the world goes. Since when it is asked for, and the seconds after which
    /// the world goes all the same: without a network it may never be whole. (Until then the world lies flat and has all of the map.)
    private var flatIsBack = true, askedForFlat: Double?, hasDrawnSince = false
    var flatReturns = 8.0
    /// Off for pictures and with nothing moving: the world is there at once.
    var fades = true
    private let signposts = OSSignposter(subsystem: "app.omniroute.santiago", category: "World")
    /// The world wants another frame although the map stands still.
    var wantsFrame: () -> Void = {}
    /// Seconds the last frame took of the main thread.
    private(set) var cpu = 0.0
    /// Keeps the numbers of this iPhone, and says when it is too much for it.
    var watch: WorldWatch? { didSet { watch?.isBehind = isBehind } }
    /// Another page lies over the map, and what is missing is still being got. Such frames are few on purpose: they say nothing about the phone, and the diary is not open.
    var isBehind = false {
        didSet {
            if isBehind !=
                oldValue { watch?.isBehind = isBehind; last = 0; if isBehind { growing = 1 } else { beginTurns() } }
        }
    }
    /// Nothing comes from the network now: there is none, or the door is closed (`WorldDoor`).
    var isAlone = false { didSet { if isAlone != oldValue { beginTurns() } } }
    /// Nothing of the picture is on its way: the world has taken the flat map's place, whole, or the map lies flat. (With the flat map's picture on the land it may be
    /// shown, but is not whole: some of the ground's own is still to come.)
    var isWhole: Bool {
        // (also when one part cannot be built: the others are on their way still)
        guard hasBegun else { return false }
        guard let camera, camera.pitch > WorldFrame.flat, isBuilt, !parts.isEmpty else { return true }
        return hasWhatThereIs && blend == 1 && growing == 1 && (context.ground?.pictures ?? .all) == .all && parts
            .allSatisfy(\.isReady)
    }
    /// There is no more to be had without the network, and all that has come is in the picture. (What falls asleep before that is thrown away.)
    var hasWhatThereIs: Bool { hasBegun && !context.feed.isBusy && context.ground?.isAtWork != true && namesStand }
    /// The names are the world's, and a frame has been drawn without the flat map's.
    private var namesStand: Bool { names.isDone && told == .done }
    /// All is built that can be, and the map has drawn a frame since: before, nobody has asked for anything.
    private var hasBegun: Bool { !isLoading && building == 0 && camera != nil }
    /// Somewhere the ground has nothing yet, as of the last frame (`MapWorld.isBare`).
    var isBare: Bool { blend > 0 && context.sight.counts == 0 && parts.contains(where: \.isBare) }
    /// Nothing more happens without somebody who looks. (Without a network it still comes in with what it has where the land is good enough, a few seconds later: `WorldEntry.waits`.)
    /// - Parameter alone: nothing more comes from the network
    func isDone(alone: Bool) -> Bool {
        isWhole || alone && hasWhatThereIs && !comesIn
    }
    /// It is on its way into the flat map's place, or will be when it has waited long enough.
    private var comesIn = false
    /// All of the last frames', for the measuring scene.
    var numbers = WorldNumbers()
    /// Seconds between the last two frames.
    private var interval = 0.0

    private struct Targets { var colour: any MTLTexture, depth: any MTLTexture, picture: any MTLTexture,
                                 away: any MTLTexture, isStored: Bool
    }

    init?(device: any MTLDevice, feed: TileFeed) {
        guard let gpu = WorldGPU(device) else { return nil }
        self.gpu = gpu
        context = WorldContext(gpu: gpu, feed: feed)
        feed.arrived = { [weak self] in self?.wantsFrame() }
        WorldStages.reach("world made")
        WorldStages.timers(after: "world made")
        builds = [
            Task { [weak self, context] in
                await context.sight.build(); WorldStages.reach("sight built"); self?.wantsFrame()
            },
            Task { await build() }
        ]
    }

    /// Begun behind another page they are not in a hurry, and all they begin is not either.
    private var builds: [Task<Void, Never>] = []
    /// The map is asked for: what is being built, and what that waits for, comes first from now on. (Swift lifts what somebody in a hurry waits for.)
    func hurry() {
        isHurried = true
        for t in builds { Task(priority: .userInitiated) { await t.value } }
    }

    /// Nobody needs it any more. (What is being built would keep it, and all it has, until the last of it is there.)
    func end() {
        builds.forEach { $0.cancel() }
        builds = []
        waiting = []
        deferred = []
        context.feed.rest()
    }

    /// Points the land in the middle may be off for the world to come in.
    static let clear = 12.0
    /// Off for pictures: they are to show everything however slowly they are taken.
    var keepsUp = true
    /// Seconds the flat map takes to give way, and to come back.
    private static let fade = 0.18
    /// How long the flat map waits for the pictures of the ground and the houses, once the land is there.
    var entry = WorldEntry()
    /// Seconds in which all of it then grows out of a map that lies tilted.
    private static let grows = 0.7
    private var isComing = false, growing = 1.0
    /// A finger is on the map: nothing grows out of it under that.
    var isHeld: () -> Bool = { false }
    /// When the network brought the last tile of the flat map (`WorldTurns`).
    var flatCameAt: () -> Double = { -.infinity }
    /// It brings them so fast that nobody has to wait for anybody (`FlatPace`).
    var isFlatQuick: () -> Bool = { false }
    /// What the phone may draw in a frame: what it could the last time.
    func start(room: Int) {
        let s = budget.strain; budget = Budget(room: room); budget.strain = s
    }

    func add(_ part: any WorldPart) {
        waiting.append((added, part, part.isFirst))
        added += 1
        if let g = part as? any WorldGround { context.ground = g }
        if part is any WorldDecks { context.awaitsDecks = true }
        // (once for all that are added together)
        if waiting.count == 1 { builds.append(Task { await buildParts() }) }
    }

    private func build() async {
        do {
            let library = try await gpu.library(WorldShaders.compose)
            compose = try await gpu.pipeline(library, "composeVertex", "composeFragment", blend: .over, into: .map)
            WorldStages.reach("compose built")
            WorldStages.reach("first built", isFirstBuilt)
            wantsFrame()
            maybeStartRest()
            finishBuild()
        } catch {
            guard !Task.isCancelled else { return }
            giveUp("no world: \(error)")
            watch?.close()
        }
    }

    /// What could not be built, for the tests: on a phone the rest goes on without it.
    private(set) var troubles: [String] = []
    private func giveUp(_ why: String) {
        troubles.append(why)
        Logger(subsystem: "app.omniroute.santiago", category: "World").error("\(why, privacy: .public)")
    }

    /// First-picture parts (`isFirst`) build ahead of the rest so the first 3D frame does not wait behind non-essential
    /// pipelines and indexes. When no added part marks `isFirst` (such as unit-test stand-ins), all build together.
    private func buildParts() async {
        let all = waiting
        waiting = []
        let first = all.filter(\.isFirst), rest = all.filter { !$0.isFirst }
        let now = first.isEmpty ? all : first
        if !first.isEmpty { deferred.append(contentsOf: rest.map { ($0.rank, $0.part) }) }
        building += now.count
        firstBuilding += now.count
        await withTaskGroup(of: Void.self) { group in
            for entry in now { group.addTask { await self.build(entry.part, entry.rank, isFirst: true) } }
        }
        guard !Task.isCancelled else { return }
        WorldStages.reach("first built", isFirstBuilt)
        wantsFrame()
        if deferred.isEmpty {
            finishBuild()
        } else {
            maybeStartRest()
        }
    }

    /// Starts deferred parts in parallel as soon as first-picture parts (`compose` + `isFirst`) are ready.
    private func maybeStartRest() {
        guard isFirstBuilt, !deferred.isEmpty else { return }
        startRest()
    }

    /// Builds all deferred parts in parallel and inserts them together in one go so they fade in softly without popping in
    /// one after another, while keeping `awaitsDecks` set until bridges are ready so ground pages never cut gaps ahead of them.
    private func startRest() {
        guard !deferred.isEmpty else { return }
        let rest = deferred
        deferred = []
        let hadDecks = rest.contains { $0.part is any WorldDecks }
        building += rest.count
        let task = Task(priority: isHurried ? .userInitiated : nil) { [weak self] in
            guard let self else { return }
            var settled = false
            defer {
                if !settled {
                    building -= rest.count
                    if hadDecks { context.awaitsDecks = false }
                }
            }
            let built: [(rank: Int, part: any WorldPart)] = await withTaskGroup(of: (Int, any WorldPart)?
                .self)
            { group in
                for (rank, part) in rest { group.addTask { await self.buildDeferred(part, rank) } }
                var ready: [(Int, any WorldPart)] = []
                for await item in group { if let item { ready.append(item) } }
                return ready
            }
            guard !Task.isCancelled else { return }
            for (rank, part) in built.sorted(by: { $0.rank < $1.rank }) {
                let at = ranks.firstIndex { $0 > rank } ?? ranks.count
                parts.insert(part, at: at)
                ranks.insert(rank, at: at)
                if let d = part as? any WorldDecks { context.decks = d }
            }
            settled = true
            if hadDecks { context.awaitsDecks = false }
            building -= rest.count
            finishBuild()
            wantsFrame()
        }
        builds.append(task)
    }

    private func buildDeferred(_ part: any WorldPart, _ rank: Int) async -> (Int, any WorldPart)? {
        let mark = signposts.beginInterval("build", "\(String(describing: type(of: part)), privacy: .public)")
        defer { signposts.endInterval("build", mark) }
        do {
            try Task.checkCancellation()
            try await part.build(gpu)
            try Task.checkCancellation()
            WorldStages.reach("built \(type(of: part))")
            return (rank, part)
        } catch {
            guard !Task.isCancelled else { return nil }
            if !part.hasNames { isNameless = true }
            giveUp("without \(type(of: part)): \(error)")
            return nil
        }
    }

    private func finishBuild() {
        guard isBuilt else { return }
        WorldStages.reach("all built")
        gpu.allIsBuilt()
        builds = []
    }

    private func build(_ part: any WorldPart, _ rank: Int, isFirst: Bool) async {
        let mark = signposts.beginInterval("build", "\(String(describing: type(of: part)), privacy: .public)")
        defer {
            building -= 1
            if isFirst { firstBuilding -= 1 }
            if part is any WorldDecks { context.awaitsDecks = false }
            signposts.endInterval("build", mark)
        }
        do {
            try Task.checkCancellation()
            try await part.build(gpu)
            try Task.checkCancellation()
            let at = ranks.firstIndex { $0 > rank } ?? ranks.count
            parts.insert(part, at: at)
            ranks.insert(rank, at: at)
            // (before the next frame, in which the ground comes first)
            if let d = part as? any WorldDecks { context.decks = d }
            WorldStages.reach("built \(type(of: part))")
            wantsFrame()
        } catch {
            guard !Task.isCancelled else { return }
            if !part.hasNames { isNameless = true }
            giveUp("without \(type(of: part)): \(error)")
        }
    }
    /// Programs, textures and packs are being made still.
    private var isLoading: Bool {
        troubles.isEmpty && (compose == nil || building > 0 || !waiting.isEmpty || !deferred.isEmpty)
    }

    // MARK: A frame

    /// - Parameters:
    ///   - pixels: of the map's picture
    ///   - due: seconds between two frames of the screen
    func prepare(_ camera: MapCamera, _ commands: any MTLCommandBuffer, pixels: SIMD2<Int>, due: Double = 1 / 60) {
        (drawn, rested) = (false, nil)
        if told == .told { told = .done }
        if askedForFlat != nil { hasDrawnSince = true }
        let isStill = self.camera == camera
        self.camera = camera
        // (without land there is nothing to look at: the flat map stays, tilted, and says nothing)
        let asks = camera.pitch > WorldFrame.flat,
            wanted = asks && compose != nil && !parts.isEmpty && context.ground != nil, began = CACurrentMediaTime()
        // (before anything big is made: a phone that has no room for it is to know so the next time)
        if wanted || asks && isLoading { watch?.wanted(began) }
        guard wanted || blend > 0, pixels.x > 0, pixels.y > 0, camera.size.width > 0 else {
            (last, isComing, comesIn, takesSight) = (0, false, false, false)
            context.sight.leave()
            entry.ends()
            turns.begin()
            context.feed.holdsMapTiles = false
            if blend == 0, !wanted, !isLoading { watch?.close() }
            return
        }
        let mark = signposts.beginInterval("prepare")
        defer { signposts.endInterval("prepare", mark) }
        let step = last == 0 ? 0 : began - last
        last = began
        // (a frame that had time says nothing about whether the phone keeps up, nor does the first second, when all is made new)
        if keepsUp, !isBehind, step > 0 {
            if hadTime { if isStill { budget.rest(min(step, 1)) } } else if blend == 1,
                                                                            began - cameAt > 1
            { budget.frame(
                interval: step,
                due: due,
                gpu: gpu.ring.gpuTime,
                draws: context.calls,
                loads: context.feed.delivered > 0
            ) }
        }
        if blend == 0 || step == 0 { cameAt = began }
        if gpu.ring.overflowed { gpu.ring.forgetOverflow(); overflowedAt = began; budget.lost() }
        context.quality = budget.quality
        context.begin()

        gpu.ring.begin(commands)
        gpu.arena.sweep(finished: gpu.ring.finished)
        var again = context.feed.deliver()
        let scale = Double(pixels.x) / Double(camera.size.width)
        // How many points the land in the middle may still be off: what is drawn there would move that much.
        let points = MapCamera.pointsPerMetre(camera.middle.latitude, camera.zoom)
        let isClear = context.ground?.off(at: camera.middle).map { $0 * points < Self.clear } ?? false
        if growing < 1, blend > 0 { growing = min(1, growing + min(step, 0.05) / Self.grows) }
        anchor.grown = growing * growing * (3 - 2 * growing)
        let (frame, settled) = anchor.frame(
            for: camera,
            scale: scale,
            time: began,
            step: step,
            isClear: isClear,
            isShown: blend > 0
        ) { self.context.foot(at: $0) }
        self.frame = frame
        // (while the camera goes along with something the plane moves in nearly every frame, and so does the map, with all that is on it: once it stands still they hear of it)
        let isOnlyLed = anchor.lead != .none && !isStill && lastHeights.y == frame.rise
        if !isOnlyLed, lastHeights != SIMD2(frame.shift, frame.rise) { lastHeights = SIMD2(
            frame.shift,
            frame.rise
        ); heightsMoved() }
        // (what stands on a bridge stood under it until that was known)
        if context.carriers != lastCarriers { lastCarriers = context.carriers; heightsMoved() }
        if isStill, blend == 1, !anchor.isLoose, anchor.lead == .none, let h = context.foot(at: camera.middle),
           abs(h - frame.shift) > 0.5, h != restedAt { restedAt = h; middleMoved() }
        context.sight.frame(camera, ground: context.look.ground)
        let held = takeTurns(began)
        for p in parts where p.prepare(frame, context) { again = true }
        if let held, context.feed.isHolding { context.soon(held) }
        makeRoom(began, isStill: isStill)
        // (with the flat map's picture on the land it is there as soon as there is land, however coarse: finer land and the ground's own pictures come in then)
        // (first-picture parts are enough to draw; the flat map's names and underlay stay until all parts are built)
        let isShown = wanted && context.ground?
            .isThere == true && (blend > 0 || isFirstBuilt) && (blend > 0 || isClear && (isComing || comes(
                began,
                camera
            )) || hasSight), goal = isShown ? 1.0 : 0.0
        if blend == 0 {
            // (from a map that is just being tilted it grows with that; else it begins flat, from the next frame on. Behind another page nobody sees it grow: it stands)
            if isShown,
               !isComing
            {
                growing = fades && isTilted && !context.isCalm && !isBehind ? 0.02 : 1; if growing < 1 { wait = max(
                    wait,
                    1
                ) }
            }
            isComing = isShown
        }
        again = again || isShown && growing < 1
        // The flat map is back under the world a few degrees before it is seen: it reads a part of its tiles again (6 of 27, measured).
        let hides = camera.pitch > (covers ? Self.hides.lowerBound : Self.hides.upperBound)
        if goal == 0, covers { wait = 3 }
        if goal == 0 || !hides, covers { cover(false) }
        if let at = askedForFlat {
            let left = flatReturns - (began - at)
            if left <= 0 { (flatIsBack, askedForFlat) = (true, nil) } else { context.soon(left) }
        }
        if wait > 0 { wait -= 1; again = true } else if blend != goal, goal == 1 || flatIsBack || !fades || isBehind {
            let by = fades && !isBehind ? min(step, 0.05) / Self.fade : 1
            blend = blend < goal ? min(1, blend + by) : max(0, blend - by)
            again = again || blend != goal
            if blend == 0 { left() }
        }
        comesIn = blend == 0 ? wanted && isFirstBuilt && isClear && context.ground?
            .isThere == true : blend != goal || growing < 1
        reach(isClear: isClear)
        // (the flat map's names lie over the world: they come back at the same tilt as the rest of it, before it is seen)
        let ours = names.isOurs
        // (a flat map that has not all of itself yet has not all of its names either)
        if let at = askedForNames, flatIsBack {
            let left = returns - (began - at)
            if left <= 0 { flatNamesAreThere() } else { context.soon(left) }
        }
        if names.frame(
            isWanted: goal == 1 && blend == 1 && hides && !isNameless,
            hasNames: isBuilt && parts.allSatisfy(\.hasNames),
            step: fades && !isBehind ? min(step, 0.05) / Double(NameShader.fade) : 1
        ) { again = true }
        if names.isOurs != ours { name(!ours) }
        if blend == 0 { names = NameShift() }
        // (as long as its picture is needed, or non-first parts are still building, the flat map goes on under the world)
        let pictures = context.ground?.pictures ?? .all, sight = context.sight
        if blend == 1, goal == 1, hides, !covers, isBuilt, pictures != .few || !sight.isPossible { cover(true) }
        // (far from where one was: until something of the ground is there the flat map comes back under the world. Not while its picture lies on the land still: which
        // pages are wanted changes under a camera that stands still too, as the land's heights come in, and what is missing then has that picture)
        if covers, goal == 1, fades, sight.isPossible, pictures == .few,
           isBare { wait = 2; sight.end(); cover(false) }
        takesSight = asks && fades && sight.isPossible && !covers && wait == 0 && pictures != .all
        if pictures == .all, sight.view != nil { sight.end(); again = true }
        if takesSight { takes() }
        sight.before(commands)
        // (also while the flat map waits for them: only what is copied is there, and without that the wait would always be the longest)
        for p in parts { p.before(commands, frame, context) }
        guard blend > 0, let targets = targets(pixels) else { follow(again || !settled); return }

        let q = Float(context.quality.resolution), used = SIMD2<Float>((SIMD2<Float>(pixels) * q).rounded(.up))
        part = used / SIMD2<Float>(pixels)
        guard let uniforms = gpu.ring.write(uniforms(frame, used)) else { follow(true); return }
        known = uniforms
        let d = MTLRenderPassDescriptor(), a = d.colorAttachments[0]!, sky = context.look.sky
        a.texture = targets.colour
        a.resolveTexture = targets.picture
        a.loadAction = .clear
        a.clearColor = MTLClearColor(red: Double(sky.x), green: Double(sky.y), blue: Double(sky.z), alpha: 1)
        a.storeAction = .multisampleResolve
        d.depthAttachment.texture = targets.depth
        d.depthAttachment.loadAction = .clear
        d.depthAttachment.clearDepth = 0
        d.depthAttachment.resolveTexture = targets.away
        d.depthAttachment.storeAction = .multisampleResolve
        guard let e = commands.makeRenderCommandEncoder(descriptor: d) else { return }
        e.label = "World"
        e.setViewport(MTLViewport(
            originX: 0,
            originY: 0,
            width: Double(used.x),
            height: Double(used.y),
            znear: 0,
            zfar: 1
        ))
        e.setScissorRect(MTLScissorRect(x: 0, y: 0, width: Int(used.x), height: Int(used.y)))
        e.setVertexBuffer(gpu.ring.buffer, offset: uniforms, index: 0)
        e.setFragmentBuffer(gpu.ring.buffer, offset: uniforms, index: 0)
        context.ground?.bind(e)
        if let mask = context.cut?.mask ?? gpu
            .uncut
        { e.setFragmentTexture(mask, index: WorldShaders.cut); e.setVertexTexture(
            mask,
            index: WorldShaders.cut
        ) }
        for pass in WorldPass.allCases {
            e.setDepthStencilState(pass == .solid || pass == .fading ? gpu.nearest : gpu.tested)
            for p in parts { p.encode(pass, e, frame, context) }
        }
        e.endEncoding()
        drawn = true
        // (as the budget counts them; a frame that took in tiles is late for the traveller all the same)
        watch?.frame(
            began,
            interval: step > 0 && !hadTime && blend == 1 && began - cameAt > 1 ? step : nil,
            due: due,
            budget: budget,
            lost: gpu.ring.failures,
            feed: context.feed,
            isWhole: blend == 1
        )
        if budget.isLow { context.soon(0.3) }
        follow(again || !settled)
        (cpu, interval) = (CACurrentMediaTime() - began, step)
    }

    private func reach(isClear: Bool) {
        #if DEBUG
            guard let land = context.ground, land.isThere else { return }
            WorldStages.reach("land")
            WorldStages.reach("land clear", isClear)
            WorldStages.reach("sight whole", context.sight.isWhole)
            WorldStages.reach("3D begins", blend > 0)
            WorldStages.reach("3D stands", blend == 1 && growing == 1)
            WorldStages.reach("names", names.isOurs)
            WorldStages.reach("ground 4/5", land.pictures != .few)
            WorldStages.reach("ground all", land.pictures == .all)
            guard let houses = parts.lazy.compactMap({ $0 as? BuildingPart }).first else { return }
            WorldStages.reach("first houses", houses.numbers.drawn > 0)
            WorldStages.reach("houses near", houses.numbers.drawn > 0 && houses.isReady)
        #endif
    }

    /// The flat map's picture is wanted in this frame.
    private var takesSight = false { didSet { if oldValue, !takesSight { context.sight.rests() } } }
    /// Called in each frame that is so.
    var takes: () -> Void = {}
    /// There is one of all that is seen, and nobody holds the map: nothing grows under a finger.
    private var hasSight: Bool { fades && context.sight.counts > 0.5 && !(isTilted && isHeld()) }
    /// In the map's pass, above its ground and under its lines and names.
    /// - Parameter ground: which ground the map shows. (After a change of the look it is the old one, until the new style is there.)
    func take(_ e: any MTLRenderCommandEncoder, pixels: SIMD2<Int>, ground: Int) {
        if takesSight, ground == context.look.ground, let camera { context.sight.take(
            e,
            camera,
            pixels: pixels,
            ground: ground
        ) }
    }
    /// The map has drawn a frame. - Parameter whole: with all of its tiles
    func drawn(whole: Bool) {
        // (one that was begun before it knew what to show again is none)
        if whole, told == .done, askedForFlat == nil || hasDrawnSince {
            if askedForNames != nil { flatNamesAreThere(); wantsFrame() }
            if askedForFlat != nil { (flatIsBack, askedForFlat) = (true, nil); wantsFrame() }
        }
        guard takesSight else { return }
        context.sight.drawn(whole: whole)
        if whole, blend == 0 { wantsFrame() }
    }

    /// The app was away, and the map drew nothing: that is no time the flat map had.
    func isBack(at now: Double) {
        if askedForFlat != nil { askedForFlat = now }
    }

    private func flatNamesAreThere() {
        askedForNames = nil
        names.flatIsThere()
    }

    /// The map lies tilted: what comes in now does not grow with the tilt.
    private var isTilted: Bool { camera.map { WorldFrame.rise(pitch: $0.pitch) > 0.3 } ?? false }
    /// Whether the flat map gives way now: nobody is to look at an empty town.
    private func comes(_ now: Double, _ camera: MapCamera) -> Bool {
        let isTime = entry.isTime(
            now,
            camera,
            isReady: parts.allSatisfy(\.isReady),
            isBare: parts.contains(where: \.isBare),
            isLoading: context.feed.isBusy || context.feed.isHolding
        )
        if !fades || isTime && !(isTilted && isHeld()) { entry.ends(); return true }
        context.soon(0.2)
        return false
    }

    /// Whose tiles are asked for first. (Where the chip cannot take the flat map's picture the world waits for its own ground.)
    /// - Returns: when to look again, seconds
    private func takeTurns(_ now: Double) -> Double? {
        let sight = context.sight, houses = parts.lazy.compactMap({ $0 as? BuildingPart }).first
        var left: Double?
        if fades, !isAlone, sight.isPossible, let camera, camera.pitch > WorldFrame.flat {
            left = turns.groundWaits(
                now,
                hasPicture: sight.counts > 0.5,
                cameAt: flatCameAt(),
                isShown: blend > 0,
                hasHouses: isFirstBuilt && houses?.hasNear ?? true,
                isQuick: isFlatQuick()
            )
        }
        context.feed.holdsMapTiles = left != nil
        WorldStages.reach("ground's turn", left == nil)
        return left
    }
    private var turns = WorldTurns()
    /// (at once: what waits is asked for before the next frame)
    private func beginTurns() {
        turns.begin()
        _ = takeTurns(CACurrentMediaTime())
    }

    /// The land and the buildings keep what they can have again up to limits of their own, together all there is: whoever comes later finds
    /// no room. Then both give a block's worth back, every two seconds at most, and a map that stands still goes on until all have asked again.
    /// Is all that there is in the picture, they ask less and less often, until the map moves.
    private func makeRoom(_ now: Double, isStill: Bool) {
        let arena = gpu.arena
        if !isStill { arena.pause = WorldArena.soonest }
        if arena.isShort || arena.isRefused, now - roomAt >= arena.pause {
            let before = arena.going
            if arena.isShort { parts.forEach { $0.makeRoom(WorldArena.block) } }
            (gaveRoom, asksAgain, roomAt) = (arena.going > before, true, now)
            arena.pause = gaveRoom || !isStill ? WorldArena.soonest : min(WorldArena.latest, arena.pause * 2)
            (arena.isShort, arena.isRefused) = (false, false)
        }
        guard arena.isShort || arena.isRefused || asksAgain else { return }
        let left = roomAt + arena.pause + 0.1 - now
        if left <= 0 { asksAgain = false }
        context.soon(gaveRoom && left > 0 ? min(0.25, left) : max(0.25, left))
    }
    private var roomAt = -Double.infinity, gaveRoom = false, asksAgain = false

    private func cover(_ all: Bool) {
        (covers, flatIsBack, askedForFlat, hasDrawnSince) = (all, false, nil, false)
        // (a world that is gone by then has nothing to say any more)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            covering(all)
            if !all, !covers, blend > 0 { askedForFlat = CACurrentMediaTime(); wantsFrame() }
        }
    }

    private func name(_ ours: Bool) {
        (askedForNames, told) = (nil, .not)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            naming(ours)
            if names.isOurs == ours { (askedForNames, told) = (ours ? nil : CACurrentMediaTime(), .told); wantsFrame() }
        }
    }

    /// Into the map's own pass.
    func compose(_ e: any MTLRenderCommandEncoder) {
        guard drawn, let compose, let targets, let frame else { return }
        let began = CACurrentMediaTime()
        let quality = context.quality, size = SIMD2(Float(targets.picture.width), Float(targets.picture.height))
        var part = part, soft = WorldSoftness(
            clip: frame.clip,
            part: part,
            size: size,
            focal: Float(frame.focal * frame.scale) * Float(quality.resolution),
            blend: Float(blend),
            taps: quality.isLight ? 8 : 20
        )
        var last = part - 0.5 / size
        e.setRenderPipelineState(compose)
        e.setDepthStencilState(gpu.always)
        e.setVertexBytes(&part, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        e.setFragmentBytes(&soft, length: MemoryLayout<WorldSoftness>.stride, index: 0)
        e.setFragmentBytes(&last, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        e.setFragmentTexture(targets.picture, index: 0)
        e.setFragmentTexture(targets.away, index: 1)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.setVertexBuffer(gpu.ring.buffer, offset: known, index: 0)
        let map = WorldOver(
            pixels: size,
            scale: Float(frame.scale),
            blend: Float(blend),
            names: Float(blend * names.share)
        )
        for p in parts { p.over(e, frame, context, map) }
        // (here a frame ends: what is drawn over the picture counts too)
        numbers.add(cpu: cpu + CACurrentMediaTime() - began, gpu: gpu.ring.gpuTime, interval: interval, context)
    }

    /// The next frame: at once, or when the slowest of what moves is worth it.
    private var pausing: Task<Void, Never>?, hadTime = false
    private func follow(_ atOnce: Bool) {
        pausing?.cancel()
        pausing = nil
        hadTime = !atOnce
        if atOnce { wantsFrame(); return }
        guard let pause = context.pause else { return }
        pausing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.001, pause - 0.004)))
            if !Task.isCancelled { self?.wantsFrame() }
        }
    }
    /// When the world last was not seen.
    private var cameAt = 0.0

    // MARK: The camera

    /// Once the map stands still: where to put its middle and zoom, without an animation, so that the land in the middle of the
    /// screen is the map's middle and the picture stays as it is. nil: nothing to do.
    func rest(_ camera: MapCamera) -> WorldAnchor.Rest? {
        let r = anchor.rest(camera) { self.context.foot(at: $0) }
        rested = r?.shift
        return r
    }
    /// The map has gone where `rest` said, and no frame has been drawn since: the plane is that high already for all that stands on it (signs, vehicles), or they would be in the wrong place
    /// for one frame. (Seen at a train let go of: 65 points.)
    private var rested: Double?
    func plane(_ f: WorldFrame) -> Double {
        rested ?? f.shift
    }
    /// The most the map may tilt for the eye to stay above the land.
    func highest(_ camera: MapCamera) -> Double {
        anchor.highest(camera) { self.context.foot(at: $0) }
    }
    /// The camera goes there: the land's height goes along in one curve.
    func fly(to p: CLLocationCoordinate2D, takes: Double, evenly: Bool = false) {
        if let h = context.foot(at: p) {
            anchor.fly(
                to: h,
                at: CACurrentMediaTime(),
                takes: takes,
                evenly: evenly,
                isShown: blend > 0 && (frame?.rise ?? 0) > 0,
                over: p
            )
        } else { anchor.lose() }
        wantsFrame()
    }

    /// The camera goes along with something, frame by frame: the plane is as high as that. (The camera's own movement asks for the frames.)
    func follow(_ l: WorldLead) {
        let isOther = (anchor.lead == .none) != (l == .none)
        anchor.follow(l)
        if isOther { wantsFrame() }
    }
    func leap() {
        anchor.leap()
    }
    /// How high above the sea the map's plane is, or is on its way to, for a camera that looks at a place. (Along with something on the land: as that is there, though the plane is still on its way.)
    func plane(at c: CLLocationCoordinate2D) -> Double {
        (anchor.lead == .land ? context.foot(at: c) : nil) ?? anchor
            .plane
    }

    /// The system is short of memory.
    func shrink() {
        parts.forEach { $0.shrink() }
        gpu.arena.pause = WorldArena.soonest
        targets = nil
        if blend == 0 { context.sight.leave() } else { context.sight.rests() }
        free()
        // (what the frames on their way still read is free only after the last of them)
        let last = gpu.ring.frame
        freeing?.cancel()
        freeing = Task { [weak self] in
            for _ in 0 ..< 40 {
                guard let self, gpu.ring.finished < last else { break }
                try? await Task.sleep(for: .milliseconds(25))
                if Task.isCancelled { return }
            }
            self?.free()
        }
    }
    private var freeing: Task<Void, Never>?
    private func free() {
        gpu.arena.sweep(finished: gpu.ring.finished)
        gpu.arena.shrink()
    }

    /// Another page lies over the map and it draws no more frames: nothing is loaded, and what can be had again goes. What is in the picture
    /// stays, so that it is there again in the first frame, all of it. That is also what has come for a picture that was not whole yet.
    func sleep() {
        watch?.close()
        context.feed.rest()
        pausing?.cancel()
        last = 0
        context.isSeen = blend > 0 || camera.map { $0.pitch > WorldFrame.flat } ?? false
        shrink()
        context.isSeen = blend > 0
    }

    /// The map is flat: nothing more is loaded, and after a while what can be had again goes.
    private func left() {
        (flatIsBack, askedForFlat) = (true, nil)
        watch?.close()
        context.feed.rest()
        // (whoever comes back may be somewhere else by then)
        context.sight.leave()
        resting?.cancel()
        resting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.restsAfter))
            if !Task.isCancelled, let self, blend == 0 { shrink() }
        }
    }
    private var resting: Task<Void, Never>?
    private static let restsAfter = 20.0

    func strain(_ s: Budget.Strain) {
        budget.strain = s
    }
    /// A finger holds the map: the camera stays where it is, and so does the land.
    func stop() {
        anchor.stop()
    }

    // MARK: What it draws into

    /// When a frame last was too much for the chip's own memory: for a while there is a copy outside of it, and less is drawn.
    private var overflowedAt = -Double.infinity
    private static let storesFor = 30.0

    private func targets(_ pixels: SIMD2<Int>) -> Targets? {
        let isStored = last - overflowedAt < Self.storesFor
        if let t = targets, t.picture.width == pixels.x, t.picture.height == pixels.y,
           t.isStored == isStored { return t }
        func texture(_ format: MTLPixelFormat, _ samples: Int, _ usage: MTLTextureUsage) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format,
                width: pixels.x,
                height: pixels.y,
                mipmapped: false
            )
            d.usage = usage
            d.storageMode = .private
            if samples > 1 {
                (d.textureType, d.sampleCount) = (.type2DMultisample, samples)
                // Never leaves the chip's own tiles: no memory at all, as long as the frame's triangles fit in there. (The simulator cannot do that.)
                #if !targetEnvironment(simulator)
                    if !isStored { d.storageMode = .memoryless }
                #endif
            }
            return gpu.device.makeTexture(descriptor: d)
        }
        guard let c = texture(WorldGPU.colour, WorldGPU.samples, .renderTarget), let z = texture(
                  WorldGPU.depth,
                  WorldGPU.samples,
                  .renderTarget
              ),
              let p = texture(WorldGPU.colour, 1, [.renderTarget, .shaderRead]), let a = texture(
                  WorldGPU.depth,
                  1,
                  [.renderTarget, .shaderRead]
              ) else { return nil }
        targets = Targets(colour: c, depth: z, picture: p, away: a, isStored: isStored)
        return targets
    }

    private func uniforms(_ f: WorldFrame, _ pixels: SIMD2<Float>) -> WorldUniforms {
        let l = context.look
        var u = WorldUniforms()
        u.clip = f.clip
        u.sun = SIMD4(l.sun, l.sunlight)
        u.sky = SIMD4(l.sky, 1)
        // (from high above, all of it is far away: what one looks at stays clear)
        u.haze = SIMD4(l.haze, max(l.hazeAway, Float(f.eye.z / max(0.2, cos(f.pitch * .pi / 180))) * 3.5))
        (u.wall, u.roof, u.edge) = (SIMD4(l.wall, 1), SIMD4(l.roof, 1), SIMD4(l.edge, 1))
        u.pixels = pixels
        // (seconds within the hour: a phone's small numbers)
        u.time = Float(f.time.truncatingRemainder(dividingBy: 3600))
        (u.eyeHeight, u.rise) = (Float(f.eye.z), Float(f.rise))
        u.focal = Float(f.focal * f.scale) * Float(context.quality.resolution)
        (u.forward, u.sink, u.bareCliffs) = (forward, sink, bareCliffs)
        (u.dark, u.satellite, u.shade) = (l.isDark ? 1 : 0, l.satellite ? 1 : 0, l.shade)
        if let c = context.cut { (u.cutAt, u.cutBy, u.cutUp) = c.uniforms(f) }
        return u
    }
}

/// What the last frames took, for the measuring scene.
struct WorldNumbers {
    private(set) var cpu: [Double] = [], gpu: [Double] = [], intervals: [Double] = []
    /// The most draws and triangles of a frame.
    private(set) var calls = 0, triangles = 0
    /// Off: nothing is kept, nothing allocated.
    var on = false { didSet { (cpu, gpu, intervals, calls, triangles) = ([], [], [], 0, 0); [
        \Self.cpu,
        \.gpu,
        \.intervals
    ].forEach { self[keyPath: $0].reserveCapacity(20_000) } } }

    mutating func add(cpu c: Double, gpu g: Double, interval: Double, _ world: WorldContext) {
        guard on, cpu.count < 20_000 else { return }
        cpu.append(c); gpu.append(g); intervals.append(interval)
        (calls, triangles) = (max(calls, world.calls), max(triangles, world.triangles))
    }

    static func share(_ v: [Double], _ p: Double) -> Double {
        v.isEmpty ? 0 : v.sorted()[min(
            v.count - 1,
            Int(Double(v.count) * p)
        )]
    }
}
