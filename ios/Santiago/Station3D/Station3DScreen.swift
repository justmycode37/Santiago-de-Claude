import SwiftUI

/// A station's inside in 3D (src/station-view.ts + station3d-solid.ts in the web app): the station as one building at
/// true heights, the walk through it step by step with a play-through, the floor filter, and the train at the platform
/// with the coach to take. Opened from a platform (`Station3DScreen(stationID:)`) the traveller picks the walk's two
/// ends; opened from a journey (`Station3DScreen(request:)`) the walk and the train come with it.
struct Station3DScreen: View {
    @State private var vm: Station3DViewModel
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(AppModel.self) private var app
    @Environment(LocationService.self) private var location
    @Environment(Addons.self) private var addons
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSteps = false

    init(stationID: String) {
        _vm = State(initialValue: Station3DViewModel(request: Station3DRequest(stationID: stationID)))
    }

    init(request: Station3DRequest) {
        _vm = State(initialValue: Station3DViewModel(request: request))
    }

    var body: some View {
        content
            .navigationTitle(vm.name)
            .navigationBarTitleDisplayMode(.inline)
            .task(id: addons.isEnabled(.station3D)) {
                if addons.isEnabled(.station3D) && vm.model == nil && vm.loadError == nil { await vm.load(settings: settingsStore.settings) }
            }
            .onAppear { app.detent = .large }
            .onDisappear { vm.stop() }
    }

    @ViewBuilder
    private var content: some View {
        if !addons.isEnabled(.station3D) {
            ContentUnavailableView {
                Label("3D stations is off", systemImage: "cube.transparent")
            } description: {
                Text("Get or switch on the 3D stations add-on to see this station in 3D.")
            } actions: {
                Button("Add-ons") { app.open(.addons) }
            }
        } else if let error = vm.loadError {
            ContentUnavailableView("No 3D view", systemImage: "building.2", description: Text(error))
        } else if vm.solid == nil {
            ProgressView("Loading the station…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            StationSceneView(vm: vm, user: vm.userPoint(location.location))
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .topTrailing) { controls }
                .safeAreaInset(edge: .bottom) { card }
        }
    }

    // MARK: Controls over the view

    private var controls: some View {
        VStack(spacing: 10) {
            Menu {
                Picker("Floor", selection: $vm.focusLevel) {
                    Text("All floors").tag(Double?.none)
                    ForEach((vm.model?.levels ?? []).reversed(), id: \.id) { l in
                        Text(l.name.isEmpty ? "Level \(StationRouter.levelShort(l.id))" : "\(StationRouter.levelShort(l.id)) · \(l.name)").tag(Double?.some(l.id))
                    }
                }
            } label: {
                roundIcon("square.3.layers.3d.down.right", active: vm.focusLevel != nil)
            }
            .accessibilityLabel("Floors")
            Button { vm.stretched.toggle() } label: { roundIcon("arrow.up.and.down", active: vm.stretched) }
                .accessibilityLabel(vm.stretched ? "True heights" : "Stretch the floors")
            Button { vm.wholeWay() } label: { roundIcon("scope", active: false) }
                .accessibilityLabel(vm.route == nil ? "The whole station" : "The whole way")
        }
        .padding(12)
    }

    private func roundIcon(_ name: String, active: Bool) -> some View {
        Image(systemName: name)
            .font(.body.weight(.semibold))
            .frame(width: 40, height: 40)
            .foregroundStyle(active ? Color.white : Palette.accentInk)
            .background(active ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.regularMaterial), in: Circle())
    }

    // MARK: The card

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            ends
            if vm.routing { ProgressView().frame(maxWidth: .infinity) }
            if let error = vm.routeError { Text(error).font(.callout).foregroundStyle(Palette.alert) }
            if let route = vm.route { walk(route) }
            if vm.train != nil || vm.trainLayout != nil { trainSection }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
    }

    private var ends: some View {
        HStack(spacing: 8) {
            endMenu("From", vm.from) { vm.setEnds(from: $0, to: vm.to) }
            Button {
                vm.setEnds(from: vm.to, to: vm.from)
            } label: { Image(systemName: "arrow.left.arrow.right") }
                .disabled(vm.from == nil && vm.to == nil)
                .accessibilityLabel("Swap start and end")
            endMenu("To", vm.to) { vm.setEnds(from: vm.from, to: $0) }
        }
        .font(.subheadline)
    }

    private func endMenu(_ title: String, _ value: Station3DPoint?, set: @escaping (Station3DPoint) -> Void) -> some View {
        Menu {
            ForEach(vm.choices, id: \.label) { c in Button(c.label) { set(c.point) } }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                Text(vm.label(of: value)).lineLimit(1).foregroundStyle(value == nil ? Palette.accentInk : .primary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        }
        .accessibilityLabel("\(title): \(vm.label(of: value))")
    }

    @ViewBuilder
    private func walk(_ route: StationRouter.Route) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(SwissTime.duration(route.seconds)).font(.headline)
            Text("· \(StationRouter.fmtDist(Double(route.length)))").foregroundStyle(.secondary)
            Spacer()
            Button(showSteps ? "Fewer" : "Steps") { withAnimation { showSteps.toggle() } }.font(.subheadline)
        }
        if let notice = route.notice {
            Label(notice, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Palette.warn)
        }
        if let a = route.fromAssumed, vm.step == nil { Text("Starts \(a.text)").font(.footnote).foregroundStyle(.secondary) }
        stepRow(route)
        if showSteps { stepList(route) }
    }

    private func stepRow(_ route: StationRouter.Route) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if let st = vm.currentStep {
                    Label(st.text, systemImage: icon(st)).font(.callout.weight(.semibold)).lineLimit(2)
                    if st.kind != .arrive {
                        Text("\(st.len > 0 ? "\(st.len) m · " : "")\(SwissTime.duration(st.seconds))").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Whole way · \(route.steps.count) steps").font(.callout.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button { vm.previous() } label: { Image(systemName: "chevron.left") }
                .disabled((vm.step ?? 0) == 0)
                .accessibilityLabel("Previous step")
            Button { vm.togglePlay(reduceMotion: reduceMotion) } label: { Image(systemName: vm.playing ? "pause.fill" : "play.fill") }
                .accessibilityLabel(vm.playing ? "Pause" : "Play the way through")
            Button { vm.next() } label: { Image(systemName: "chevron.right") }
                .disabled((vm.step ?? -1) >= route.steps.count - 1)
                .accessibilityLabel("Next step")
            if settingsStore.settings.firstPerson {
                Button {
                    vm.firstPerson.toggle()
                    if vm.firstPerson {
                        if vm.step == nil { vm.go(toStep: 0) }
                        vm.play(reduceMotion: false)
                    } else { vm.pause(); vm.reframe() }
                } label: { Image(systemName: vm.firstPerson ? "eye.fill" : "eye") }
                    .accessibilityLabel(vm.firstPerson ? "Leave first person" : "Walk it in first person")
            }
        }
        .font(.title3)
        .buttonStyle(.borderless)
    }

    private func stepList(_ route: StationRouter.Route) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(route.steps.enumerated()), id: \.offset) { i, st in
                    Button { vm.go(toStep: i) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: icon(st)).frame(width: 22).foregroundStyle(st.warn ? Palette.warn : Palette.accentInk)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(st.text).foregroundStyle(.primary).multilineTextAlignment(.leading)
                                if st.kind != .arrive {
                                    Text("\(st.len > 0 ? "\(st.len) m · " : "")\(SwissTime.duration(st.seconds))").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 6)
                        .background(vm.step == i ? Palette.line.opacity(0.35) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxHeight: 220)
    }

    private func icon(_ st: StationRouter.Step) -> String {
        switch st.kind {
        case .walk: return "figure.walk"
        case .stairs: return "figure.stairs"
        case .escalator: return st.dir == "down" ? "arrow.down.right" : "arrow.up.right"
        case .ramp: return "line.diagonal"
        case .elevator: return "arrow.up.arrow.down.square"
        case .arrive: return "mappin.and.ellipse"
        }
    }

    // MARK: The train

    @ViewBuilder
    private var trainSection: some View {
        Divider()
        if let t = vm.train {
            HStack(alignment: .firstTextBaseline) {
                Text([t.line, t.headsign.isEmpty ? nil : "to \(t.headsign)"].compactMap { $0 }.joined(separator: " ")).font(.subheadline.weight(.semibold))
                Spacer()
                Picker("Class", selection: $vm.travelClass) {
                    Text("1st").tag(1)
                    Text("2nd").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 110)
            }
            if let coaches = vm.coaches, coaches.contains(where: { !$0.sectors.isEmpty }) {
                CoachStripView(coaches: coaches, chosen: vm.chosenCar)
            }
            Text(trainHint(t)).font(.footnote).foregroundStyle(vm.plan?.coachID != nil || vm.plan?.nearest != nil ? Color.primary : Color.secondary)
            if let crowd = vm.crowd {
                HStack(spacing: 14) {
                    Text("Expected").font(.caption).foregroundStyle(.secondary)
                    CrowdBars(label: "1st", level: crowd.first)
                    CrowdBars(label: "2nd", level: crowd.second)
                }
            }
        } else if vm.typicalTrain {
            Text("A typical train at the platform: where yours stops isn't known.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func trainHint(_ t: Station3DTrain) -> String {
        if let plan = vm.plan {
            let end = t.role == .board ? plan.board : plan.alight
            let sector = end?.door?.sector.map { " · sector \($0)" } ?? ""
            if plan.nearest != nil { return "Nearest door\(sector). " + nearestWhy(plan) }
            if plan.coachID != nil {
                let walk = end?.seconds.map { " · \(SwissTime.duration($0)) walk" } ?? ""
                return (t.role == .board ? "Get on here" : "You get off here") + sector + walk
            }
            switch plan.missing {
            case .portion?: return "The train splits on the way and the data doesn't say which part goes where you get off."
            case .travelClass?: return "No open coach of your class is listed for this train."
            case .wheelchair?: return "No coach with wheelchair spaces is listed for this train."
            case .unreachable?: return "No coach door could be walked to in the model."
            case .unmatched?: return "The coaches at the two ends don't match."
            case nil: break
            }
        }
        switch vm.trainMissing {
        case .nokey?, .noFormation?: return "The order of the coaches isn't published for this train."
        case .operatorUnknown?: return "The formation service doesn't cover this railway."
        case .unplaced?: return "The coaches are known, but not where they stop here."
        case .failed?: return "The train's formation couldn't be loaded."
        case nil: return vm.coaches == nil ? "Looking up the train's coaches…" : ""
        }
    }

    private func nearestWhy(_ plan: CoachPlan.Result) -> String {
        switch plan.nearest {
        case "formation": return "None of the coaches suits your settings."
        case "sectors": return "Where its \(vm.travelClass == 1 ? "1st" : "2nd") class coaches are isn't published for this train."
        default: return "Where the train stops isn't known."
        }
    }
}
