import BluetoothMessaging
import SwiftUI

enum EmergencyRoute: Hashable, Identifiable { case home, call(PeerID); var id: Self { self } }

extension Color {
    // White text is readable on both, in light and dark mode.
    static let help = Color(red: 0.75, green: 0.13, blue: 0.10), safe = Color(red: 0.09, green: 0.45, blue: 0.24), practice = Color(red: 0.62, green: 0.36, blue: 0)
    init(light: Color, dark: Color) { self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) }) }
}

/// Says on every screen that nothing has happened.
struct PracticeMark: View {
    var body: some View {
        Label("PRACTICE", systemImage: "graduationcap.fill").font(.headline).foregroundStyle(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 10).background(Color.practice, in: .rect(cornerRadius: 14))
            .accessibilityLabel("Practice. This is not a real emergency.")
    }
}

struct EmergencyView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var practice = false
    @State private var withPlace = false
    private var emergency: Emergency { model.emergency }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) { if let m = emergency.mine { MyCall(mine: m) } else { choices } }
                    .padding(20).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            .navigationTitle("Emergency").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { model.finder.locate(true) } // so that the position is there when it is needed
            .onDisappear { model.finder.locate(false) }
        }
    }
    @ViewBuilder private var choices: some View {
        if practice { PracticeMark() }
        VStack(spacing: 8) {
            HoldButton(title: "I need help", hint: "Hold for 3 seconds", symbol: "sos", color: practice ? .practice : .help, practice: practice) { emergency.callForHelp(practice: practice) }
            Text("Everyone nearby will see where you are.").font(.subheadline).foregroundStyle(.secondary)
        }
        VStack(spacing: 8) {
            Button { emergency.iAmSafe(practice: practice, withPlace: withPlace) } label: { BigLabel(title: "I am safe", hint: "Press once", symbol: "checkmark.circle.fill", color: .safe) }.buttonStyle(.plain)
            Text("People who have a chat with you will see it.").font(.subheadline).foregroundStyle(.secondary)
            Toggle("Add where I am", isOn: $withPlace).padding(.top, 12)
            if let s = emergency.safe { said(s) }
        }
        Divider()
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Practice", isOn: $practice)
            Text("Everything works as usual, and everybody sees that it is only practice.").font(.footnote).foregroundStyle(.secondary)
        }
        EmergencyNumber()
        if !emergency.hidden.isEmpty {
            VStack(alignment: .leading) {
                Text("Hidden: " + emergency.hidden.values.sorted().joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary)
                Button("Show hidden people again") { emergency.showHidden() }
            }
        }
    }
    private func said(_ s: Emergency.Safe) -> some View {
        let time = (s.notice.time ?? Date()).formatted(date: .omitted, time: .shortened)
        return Label((s.notice.practice ? "Practice: you" : "You") + " said at \(time) that you are safe. "
                     + (s.phones.map { "Passed to \($0) \($0 == 1 ? "phone" : "phones")." } ?? "Nobody in range yet. Goes out when somebody comes."), systemImage: s.phones == nil ? "clock" : "checkmark")
            .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EmergencyNumber: View {
    var body: some View {
        Label("This reaches phones nearby that use Mesh. Call the emergency number too if your phone has service.", systemImage: "phone.fill").font(.subheadline)
    }
}

private struct BigLabel: View {
    let title: String, hint: String, symbol: String, color: Color
    var progress = 0.0
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 16))
        row {
            Image(systemName: symbol).font(.system(size: 40, weight: .semibold)).frame(width: 64).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.title.bold()); Text(hint).font(.body) }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white).padding(20).frame(maxWidth: .infinity, minHeight: 112)
        .background(alignment: .leading) { GeometryReader { g in Color.black.opacity(0.35).frame(width: g.size.width * progress) } }
        .background(color).clipShape(.rect(cornerRadius: 24)).contentShape(.rect)
    }
}

/// Fills up while it is held; letting go earlier does nothing. The gesture measures the time, not the animation, which can be
/// switched off. VoiceOver and Switch Control get a question instead.
private struct HoldButton: View {
    let title: String, hint: String, symbol: String, color: Color
    var practice = false
    let action: () -> Void
    @State private var holding = false
    @State private var asking = false
    var body: some View {
        BigLabel(title: title, hint: holding ? "Keep holding" : hint, symbol: symbol, color: color, progress: holding ? 1 : 0)
            .animation(holding ? .linear(duration: 3) : .easeOut(duration: 0.2), value: holding)
            .onLongPressGesture(minimumDuration: 3, maximumDistance: 80) {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                action()
            } onPressingChanged: { holding = $0 }
            .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityAddTraits(.isButton).accessibilityHint("Everyone nearby will see where you are.")
            .accessibilityAction { asking = true }
            .confirmationDialog(practice ? "Start a practice call?" : "Call for help now?", isPresented: $asking, titleVisibility: .visible) {
                Button(practice ? "Start practice" : "Call for help", role: practice ? nil : .destructive, action: action)
            } message: { Text(practice ? "Everybody sees that it is only practice." : "This is not practice. Everyone nearby will see where you are.") }
    }
}

/// Our call is on its way; everything here can be added, nothing has to be.
private struct MyCall: View {
    let mine: Emergency.Mine
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    @State private var text = ""
    @State private var ending = false
    var body: some View {
        if mine.practice { PracticeMark() }
        VStack(alignment: .leading, spacing: 10) {
            Text("Your call for help").font(.title2.bold())
            TimelineView(.periodic(from: .now, by: 5)) { _ in Label(state, systemImage: mine.waiting ? "clock" : "checkmark").font(.headline) }
            ForEach(mine.answers.sorted { $0.date > $1.date }) { Label($0.words, systemImage: $0.kind == .read ? "eye" : "figure.walk") }
            if mine.call.place == nil {
                Label(model.finder.denied ? "Your place is missing: allow location for Mesh in Settings." : "Your place is missing. It is added as soon as it is known.", systemImage: "location.slash").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20))

        Text("What is wrong?").font(.headline)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 280 : 140), spacing: 10)], spacing: 10) {
            ForEach(HelpCall.Needs.all, id: \.1) { n, name, symbol in
                let on = mine.call.needs.contains(n)
                Button { model.emergency.edit { c in if on { c.needs.remove(n) } else { c.needs.insert(n) } } } label: {
                    VStack(spacing: 6) { Image(systemName: symbol).font(.title2); Text(name).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center) }
                        .frame(maxWidth: .infinity, minHeight: 76).padding(.vertical, 4)
                        .foregroundStyle(on ? .white : .primary).background(on ? Color.help : Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        Stepper(value: Binding(get: { mine.call.people ?? 0 }, set: { n in model.emergency.edit { $0.people = n == 0 ? nil : n } }), in: 0...254) {
            Text(mine.call.people.map { $0 == 1 ? "1 person" : "\($0) people" } ?? "How many people?")
        }
        let floor = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        floor {
            Text("Floor").frame(maxWidth: .infinity, alignment: .leading)
            Picker("Floor", selection: Binding(get: { mine.call.floor }, set: { f in model.emergency.edit { $0.floor = f } })) {
                Text("Not given").tag(Int?.none)
                ForEach((-5...60).reversed(), id: \.self) { Text(floorName($0)).tag(Int?.some($0)) }
            }
        }
        TextField("What else should others know?", text: $text, axis: .vertical).lineLimit(2...4)
            .padding(14).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14))
            .onAppear { text = mine.call.text }
            .onChange(of: text) { _, t in
                if t.utf8.count > HelpCall.maxText { text = String(t.dropLast()) } else if t != mine.call.text { model.emergency.edit { $0.text = t } }
            }
        EmergencyNumber()
        if mine.practice { HoldButton(title: "I really need help", hint: "Hold for 3 seconds. This is no longer practice.", symbol: "sos", color: .help) { model.emergency.callForHelp(practice: false) } }
        Button { ending = true } label: { Text(mine.practice ? "End the practice" : "End the call").font(.headline).frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.bordered)
            .confirmationDialog(mine.practice ? "End the practice?" : "End the call?", isPresented: $ending, titleVisibility: .visible) { Button(mine.practice ? "End the practice now" : "I no longer need help", role: .destructive) { model.emergency.endCall() } }
    }
    private var state: String {
        let passed = mine.phones.map { "Passed to \($0) \($0 == 1 ? "phone" : "phones")" }
        guard mine.waiting else { return passed ?? "Sending" }
        return (passed.map { $0 + ", last at " + (mine.sent ?? Date()).formatted(date: .omitted, time: .shortened) + ". Nobody in range now." } ?? "Nobody in range yet.") + " Keeps trying."
    }
}

/// Above the chats: somebody calls for help, or we do.
struct CallRow: View {
    let call: Emergency.Call
    @Environment(AppModel.self) private var model
    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { t in
            HStack(spacing: 12) {
                Image(systemName: call.over ? "checkmark.circle" : "sos").font(.system(size: 22, weight: .bold)).frame(width: 44)
                VStack(alignment: .leading, spacing: 2) {
                    if call.practice { Text("PRACTICE").font(.caption.bold()) }
                    Text(call.over ? "\(call.name) ended the call" : "\(call.name) needs help").font(.headline)
                    if !call.over {
                        let d = model.emergency.describe(call)
                        if !d.isEmpty { Text(d).font(.subheadline) }
                        Text(heard(call, t.date)).font(.subheadline)
                    }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(call.over ? AnyShapeStyle(.primary) : AnyShapeStyle(.white)).frame(minHeight: 60).contentShape(.rect)
        }
    }
}
func heard(_ c: Emergency.Call, _ now: Date) -> String {
    let s = now.timeIntervalSince(c.heard)
    if c.silent(now) { return "Silent since \(c.heard.formatted(date: Calendar.current.isDateInToday(c.heard) ? .omitted : .abbreviated, time: .shortened))" }
    return s < 60 ? "Heard just now" : "Heard \(Int(s / 60)) min ago"
}

/// The call of somebody else, with what we can do.
struct CallView: View {
    let person: PeerID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var find: Place?
    @State private var hiding = false
    var body: some View {
        NavigationStack {
            ScrollView {
                if let c = model.emergency.call(of: person) {
                    TimelineView(.periodic(from: .now, by: 5)) { t in
                        VStack(alignment: .leading, spacing: 20) { content(c, t.date) }.padding(20).frame(maxWidth: 560).frame(maxWidth: .infinity)
                    }
                } else { ContentUnavailableView("This call is gone", systemImage: "sos") }
            }
            .navigationTitle("Call for help").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { model.finder.locate(true) }
            .onDisappear { model.finder.locate(false) }
            .sheet(item: $find) { FindView(place: $0) }
        }
    }
    @ViewBuilder private func content(_ c: Emergency.Call, _ now: Date) -> some View {
        if c.practice { PracticeMark() }
        VStack(alignment: .leading, spacing: 4) {
            Text(c.over ? "\(c.name) ended the call" : "\(c.name) needs help").font(.title.bold())
            if model.conversation(person.hex)?.verified == true { Label("You verified this person", systemImage: "checkmark.seal.fill").font(.subheadline).foregroundStyle(.tint) }
            else { Text("Nobody has checked this name.").font(.subheadline).foregroundStyle(.secondary) }
            Text(heard(c, now)).font(.subheadline).foregroundStyle(.secondary)
            if c.call.kind == .batteryEmpty { Label("The battery of this phone is about to die.", systemImage: "battery.0percent").font(.subheadline.bold()) }
        }
        VStack(alignment: .leading, spacing: 10) {
            if let w = c.call.needs.words { Label(w, systemImage: "cross.case.fill").font(.headline) }
            if !c.call.text.isEmpty { Label(c.call.text, systemImage: "text.quote") }
            if let n = c.call.people { Label(n == 1 ? "1 person" : "\(n) people", systemImage: "person.2.fill") }
            if let f = c.call.floor { Label(floorName(f), systemImage: "stairs") }
            if let p = c.call.place {
                Label((model.emergency.direction(to: c) ?? "Waiting for your own position") + ", accurate to about \(metres(p.accuracy))", systemImage: "location.fill")
                let age = p.age + now.timeIntervalSince(c.heard)
                if age > 120 { Label("The place is \(Int(age / 60)) minutes old", systemImage: "clock") }
            } else { Label("The place is not known", systemImage: "location.slash") }
            if let s = c.call.since { Label("Calling since \(s.formatted(date: Calendar.current.isDateInToday(s) ? .omitted : .abbreviated, time: .shortened))", systemImage: "clock") }
            if let b = c.call.battery { Label("Battery \(b)%", systemImage: "battery.50percent") }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16).background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20))

        if let p = c.call.place {
            Button { find = Place(latitude: p.latitude, longitude: p.longitude, accuracy: p.accuracy, label: c.name) } label: { Label("Show on compass", systemImage: "safari").font(.headline).frame(maxWidth: .infinity, minHeight: 44) }
                .buttonStyle(.prominent)
        }
        if !c.over {
            VStack(spacing: 10) {
                answer(c, .read, "I have read it", "eye")
                answer(c, .onTheWay, "On my way", "figure.walk")
                answer(c, .toldEmergencyServices, "I told the emergency services", "phone.fill")
            }
        }
        if !c.answers.isEmpty {
            VStack(alignment: .leading, spacing: 8) { Text("Others").font(.headline); ForEach(c.answers) { Text($0.words).font(.subheadline) } }
        }
        Button("Hide \(c.name) on this phone") { hiding = true }.foregroundStyle(.secondary)
            .confirmationDialog("You will see no more calls from \(c.name).", isPresented: $hiding, titleVisibility: .visible) {
                Button("Hide \(c.name)", role: .destructive) { model.emergency.hide(person); dismiss() }
            }
    }
    private func answer(_ c: Emergency.Call, _ kind: HelpAnswer.Kind, _ title: String, _ symbol: String) -> some View {
        let done = c.mine.contains(kind)
        return Button { model.emergency.answer(person, kind) } label: {
            VStack(spacing: 2) {
                Label(title, systemImage: done ? "checkmark" : symbol).font(.headline)
                if done { Text(model.emergency.isWaiting(kind, to: person) ? "Nobody in range. Goes out when somebody comes." : "Sent").font(.footnote) }
            }
            .frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(.bordered).disabled(done)
    }
}
