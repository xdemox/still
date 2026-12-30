import AppKit
import EventKit
import SwiftUI

private func adaptive(_ light: NSColor, _ dark: NSColor) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
    })
}
private let ink = adaptive(NSColor(srgbRed: 0.94, green: 0.93, blue: 0.90, alpha: 1), NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1))
private let surface = adaptive(NSColor(srgbRed: 0.90, green: 0.90, blue: 0.88, alpha: 1), NSColor(srgbRed: 0.15, green: 0.16, blue: 0.20, alpha: 1))
private let mint = adaptive(NSColor(srgbRed: 0.18, green: 0.34, blue: 0.46, alpha: 1), NSColor(srgbRed: 0.65, green: 0.77, blue: 0.83, alpha: 1))
private let paper = adaptive(NSColor(srgbRed: 0.16, green: 0.18, blue: 0.20, alpha: 1), NSColor(srgbRed: 0.94, green: 0.93, blue: 0.90, alpha: 1))
private let muted = adaptive(NSColor(srgbRed: 0.34, green: 0.36, blue: 0.38, alpha: 1), NSColor(srgbRed: 0.71, green: 0.72, blue: 0.74, alpha: 1))
private let rule = paper.opacity(0.18)
private let coral = adaptive(NSColor(srgbRed: 0.58, green: 0.27, blue: 0.25, alpha: 1), NSColor(srgbRed: 0.92, green: 0.64, blue: 0.60, alpha: 1))
private let plum = adaptive(NSColor(srgbRed: 0.50, green: 0.33, blue: 0.47, alpha: 1), NSColor(srgbRed: 0.76, green: 0.60, blue: 0.74, alpha: 1))
private let buttonText = adaptive(.white, NSColor(srgbRed: 0.10, green: 0.13, blue: 0.16, alpha: 1))

private enum RailLayout {
    static let buttonHeight: CGFloat = 44
    static let spacing: CGFloat = 2
    static let padding: CGFloat = 12
    static let height = 4 * buttonHeight + 3 * spacing + 2 * padding
}

private struct StillSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? mint : paper.opacity(0.22))
                .frame(width: 36, height: 20)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 16, height: 16).padding(2)
                }
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

@MainActor
final class EdgeState: ObservableObject {
    @Published var expanded = false
    @Published var pinned = false
    var resize: ((_ fillScreen: Bool) -> Void)?
    var resizeFromCorner: ((NSPoint?) -> Void)?
    @Published var wide = false

    func setWide(_ value: Bool, fillScreen: Bool = false) {
        wide = value
        expanded = true
        resize?(fillScreen)
    }

    func setExpanded(_ value: Bool) {
        expanded = value
        if !value { pinned = false; wide = false }
        resize?(false)
    }
}

// Keeps the reading position when the panel collapses, because SwiftUI then discards the scroll view.
private final class ReadingSpot {
    var notesOffset: CGFloat = 0
    var line: String?
    var focusPending = false
    var restored = false
}

struct StillView: View {
    @AppStorage("StillAppearance") private var appearance = "system"
    @ObservedObject var model: Library
    @ObservedObject var edge: EdgeState
    @State private var libraryFilter = "All"
    @State private var selectedDate = Date()
    @State private var calendarMonth = Date()
    @State private var filterDate = false
    @State private var topicFilter = "All topics"
    @State private var speakerFilter = "All speakers"
    @State private var asking = false
    @State private var showSchedule = false
    @State private var scheduleDate = Date.now.addingTimeInterval(600)
    @StateObject private var agenda = Agenda()
    @State private var title = ""
    @State private var query = ""
    @State private var deleting: Meeting?
    @State private var regenerating: Meeting?
    @State private var removingAudio: Meeting?
    @State private var naming: Line?
    @State private var speakerName = ""
    @State private var correcting: Line?
    @State private var correctedText = ""
    @State private var detailMode = DetailMode.notes
    @State private var focusLine: String?
    @State private var spot = ReadingSpot()
    @State private var notesPosition = ScrollPosition()
    @State private var finding = false
    @State private var findText = ""
    @FocusState private var findFocused: Bool
    @State private var showAllSuggestions = false
    private enum DetailMode: String, CaseIterable { case notes = "Notes", transcript = "Transcript" }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if edge.wide { widePanel }
            else if edge.expanded { panel } else { rail }
        }
        .preferredColorScheme(appearance == "day" ? .light : appearance == "night" ? .dark : nil)
        .foregroundStyle(paper)
        .confirmationDialog("Regenerate this transcript?", isPresented: Binding(get: { regenerating != nil }, set: { if !$0 { regenerating = nil } }), titleVisibility: .visible) {
            Button("Regenerate transcript") { if let regenerating { model.transcribe(regenerating) }; regenerating = nil }
            Button("Cancel", role: .cancel) { regenerating = nil }
        } message: { Text("Still will use the saved audio and current speech model. It will back up the current transcript. Notes, audio, and kept actions will stay.") }
        .confirmationDialog("Delete this meeting?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete meeting", role: .destructive) { if let deleting { model.delete(deleting) }; deleting = nil }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("This deletes the recording, transcript, and notes from this Mac.") }
        .confirmationDialog("Delete the audio?", isPresented: Binding(get: { removingAudio != nil }, set: { if !$0 { removingAudio = nil } }), titleVisibility: .visible) {
            Button("Delete audio", role: .destructive) { if let removingAudio { model.removeAudio(removingAudio) }; removingAudio = nil }
            Button("Cancel", role: .cancel) { removingAudio = nil }
        } message: { Text("The transcript, notes, and actions will stay. Audio playback will no longer be available.") }
        .alert("Correct transcript", isPresented: Binding(get: { correcting != nil }, set: { if !$0 { correcting = nil } })) {
            TextField("Passage", text: $correctedText)
            Button("Save") { if let correcting, let meeting = model.current { model.correct(correcting, text: correctedText, in: meeting) }; correcting = nil }
            Button("Cancel", role: .cancel) { correcting = nil }
        }
        .alert("Name this speaker", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $speakerName)
            Button("Save") {
                if let naming, let meeting = model.current { model.nameSpeaker(speakerName, line: naming, in: meeting) }
                naming = nil
            }
            Button("Cancel", role: .cancel) { naming = nil }
        } message: { Text("This name applies to the selected transcript passage.") }
    }

    private var rail: some View {
        VStack(spacing: RailLayout.spacing) {
            railButton("calendar", "Agenda", .agenda)
            railButton(model.state == .recording ? "record.circle.fill" : "mic", "Record", .record)
            railButton("text.alignleft", "Recordings", .library)
            railButton("checkmark.circle", "Follow-ups", .followUps)
        }
        .padding(.vertical, RailLayout.padding)
        .frame(width: 56)
        .background(ink, in: UnevenRoundedRectangle(topLeadingRadius: 28, bottomLeadingRadius: 28))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    }

    private func railButton(_ symbol: String, _ label: String, _ page: Library.Page) -> some View {
        Button {
            if page == .library, model.page == .library, edge.expanded { model.selected = nil }
            model.page = page
            edge.setExpanded(true)
        } label: {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .foregroundStyle(page == .record ? coral : page == .followUps ? Color.purple.opacity(0.75) : Color(red: 0.55, green: 0.64, blue: 0.76))
                .frame(width: 48, height: RailLayout.buttonHeight)
                .background(model.page == page && edge.expanded ? paper.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private var panel: some View {
        HStack(spacing: 14) {
        VStack(spacing: 0) {
            header
            banner
            Group {
                switch model.page {
                case .record: recordPage
                case .library: libraryPage
                case .followUps: followUpsPage
                case .agenda: agendaPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer
        }
        .frame(maxWidth: .infinity)
        .background(ink, in: RoundedRectangle(cornerRadius: 28))
        .clipShape(RoundedRectangle(cornerRadius: 28))
        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(rule).allowsHitTesting(false) }
        rail.frame(width: 56)
        }
    }

    private var footer: some View {
        HStack(spacing: 7) {
            if edge.wide {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .rotationEffect(.degrees(90))
                    .foregroundStyle(muted)
                    .frame(width: 28, height: 28)
                    .overlay { ResizeGrip { edge.resizeFromCorner?($0) } }
            }
            Image(systemName: "lock.shield")
            Text("Offline · Stored on this Mac")
            Spacer()
            Text("STILL")
                .tracking(3)
                .foregroundStyle(muted.opacity(0.8))
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(mint.opacity(0.8))
        .padding(.leading, edge.wide ? 10 : 22).padding(.trailing, 22)
        .frame(height: 37)
        .overlay(alignment: .top) { Divider().overlay(rule) }
    }

    private var themeMenu: some View {
        Menu {
            Picker("Appearance", selection: $appearance) {
                Text("Follow Mac").tag("system")
                Text("Day").tag("day")
                Text("Night").tag("night")
            }
        } label: {
            Image(systemName: "circle.lefthalf.filled").foregroundStyle(muted)
                .frame(width: 25, height: 25)
        }.menuStyle(.borderlessButton).fixedSize().help("Appearance").accessibilityLabel("Appearance")
    }

    private var header: some View {
        HStack(spacing: 11) {
            if model.page == .library, model.current != nil { backButton }
            else {
                Text(model.page == .record ? "Capture" : model.page == .library ? "Recordings" : model.page == .followUps ? "Follow-ups" : "Agenda")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(muted)
            }
            Spacer()
            if model.state == .recording {
                Circle().fill(coral).frame(width: 6, height: 6).accessibilityLabel("Recording")
            }
            themeMenu
            iconButton(edge.pinned ? "pin.fill" : "pin", edge.pinned ? "Unpin panel" : "Pin panel",
                       color: edge.pinned ? mint : muted) { edge.pinned.toggle() }
            iconButton("chevron.right", "Collapse panel") { edge.setExpanded(false) }
        }
        .padding(.horizontal, 22)
        .frame(height: 45)
    }

    private var backButton: some View {
        Button { model.selected = nil } label: { Label("Recordings", systemImage: "chevron.left").contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(mint).font(.system(size: 11, weight: .medium))
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            tab("Record", icon: "circle.dotted.circle", page: .record)
            tab("Library", icon: "text.alignleft", page: .library)
            tab("Follow-ups", icon: "checkmark.circle", page: .followUps)
            tab("Agenda", icon: "calendar", page: .agenda)
        }
        .padding(.horizontal, 22)
        .overlay(alignment: .bottom) { Rectangle().fill(rule).frame(height: 1) }
    }

    private func tab(_ title: String, icon: String, page: Library.Page) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { model.page = page }
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(model.page == page ? mint : muted)
                .frame(maxWidth: .infinity, minHeight: 39)
                .overlay(alignment: .bottom) { if model.page == page { Capsule().fill(mint).frame(height: 2) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.page == page ? .isSelected : [])
    }

    @ViewBuilder private var banner: some View {
        if model.quitWhenDone {
            banner("Transcribing… Still will quit when done. Close this message to keep Still open.",
                   closeLabel: "Keep Still open") { model.quitWhenDone = false }
        } else if let notice = model.notice {
            banner(notice, closeLabel: "Dismiss message") { model.notice = nil }
        }
    }

    private func banner(_ text: String, closeLabel: String, close: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
            iconButton("xmark", closeLabel, color: paper, action: close)
        }
        .font(.system(size: 11))
        .foregroundStyle(paper)
        .padding(10)
        .background(surface)
        .padding(.horizontal, 22)
        .padding(.top, 12)
    }

    private var recordPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text(model.state == .recording ? "Recording" : "New recording")
                        .font(.system(size: 22, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Menu {
                        Picker("Script hint", selection: $model.language) {
                            Text("Automatic").tag("auto")
                            Text("English").tag("en")
                            Text("French").tag("fr")
                            Text("German").tag("de")
                            Text("Italian").tag("it")
                            Text("Spanish").tag("es")
                            Text("Russian").tag("ru")
                        }
                    } label: { Image(systemName: "globe").foregroundStyle(muted) }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Parakeet detects language automatically. A hint can help it choose the writing script.")
                    .accessibilityLabel("Transcription script hint")
                    .disabled(model.state != .idle)
                }
                TimelineView(.periodic(from: .now, by: model.state == .recording ? 0.12 : 10)) { _ in
                    HStack(spacing: 15) {
                        Text(clockText(model.elapsed))
                            .font(.system(size: 34, weight: .regular))
                            .foregroundStyle(model.state == .recording ? paper : muted)
                            .accessibilityLabel("Elapsed time \(clockText(model.elapsed))")
                        Spacer(minLength: 0)
                        meter(model.level)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 78)
                    .background(surface, in: RoundedRectangle(cornerRadius: 12))
                }
                if let active = model.active {
                    Text(active.title).font(.system(size: 13, weight: .medium))
                    if !active.marks.isEmpty {
                        Text("Marks  " + active.marks.map(clockText).joined(separator: " · "))
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(mint)
                    }
                } else {
                    TextField("Meeting name (optional)", text: $title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .padding(10)
                        .background(paper.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        .disabled(model.state != .idle)
                }
                if model.state == .idle {
                VStack(spacing: 0) {
                    source("Microphone", detail: "Your voice and the room", icon: "mic", enabled: $model.mic)
                    Rectangle().fill(rule).frame(height: 1)
                    source("Mac audio", detail: "Calls and other sound from this Mac", icon: "speaker.wave.2", enabled: $model.mac)
                }
                .disabled(model.state != .idle)
                }
                if model.state == .idle {
                    HStack {
                        Text("Live transcript preview").font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Toggle("Live transcript preview", isOn: $model.liveEnabled)
                            .labelsHidden().toggleStyle(StillSwitch())
                            .frame(width: 42, alignment: .trailing)
                    }
                }
                if model.state == .recording, model.mic {
                    HStack {
                        Label(model.micMuted ? "Microphone muted" : "Microphone recording",
                              systemImage: model.micMuted ? "mic.slash.fill" : "mic.fill")
                            .foregroundStyle(model.micMuted ? coral : muted)
                        Spacer()
                        Button(model.micMuted ? "Unmute mic" : "Mute mic") { model.toggleMicrophoneMute() }
                            .buttonStyle(.plain).foregroundStyle(mint)
                    }.font(.system(size: 12, weight: .medium)).padding(12)
                        .background(surface, in: RoundedRectangle(cornerRadius: 10))
                }
                HStack(spacing: 8) {
                    primary(
                        model.state == .recording ? "Stop & save" : model.state == .starting ? "Starting…" : model.state == .stopping ? "Saving…" : "Start recording",
                        icon: model.state == .recording ? "stop.fill" : "record.circle",
                        tint: model.state == .recording ? coral : mint
                    ) {
                        Task {
                            if model.state == .recording { await model.stop(); title = "" }
                            else { await model.start(title: title) }
                        }
                    }
                    .disabled(model.state == .starting || model.state == .stopping || (!model.mic && !model.mac))
                    if model.state == .recording {
                        Button { model.mark() } label: { Label("Mark", systemImage: "bookmark").padding(.horizontal, 5) }
                            .help("Mark this moment")
                    }
                }
                HStack {
                    if model.state == .idle {
                        Button { model.importAudio() } label: { Label("Import audio", systemImage: "square.and.arrow.down") }
                            .buttonStyle(.plain)
                            .foregroundStyle(mint)
                        Spacer()
                    }
                    Text(model.state == .recording ? "Add a mark to find this moment later." : "Tell everyone before you record.")
                        .foregroundStyle(muted)
                }
                .font(.system(size: 10))
                if model.state == .idle {
                    if let due = model.scheduledDate {
                        HStack {
                            Label("Scheduled for \(due.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock")
                            Spacer()
                            Button("Cancel") { model.cancelSchedule() }.buttonStyle(.plain).foregroundStyle(mint)
                        }.font(.system(size: 11)).foregroundStyle(muted)
                    } else {
                        Button { showSchedule.toggle() } label: { Label("Schedule recording", systemImage: "clock") }
                            .buttonStyle(.plain).foregroundStyle(mint).font(.system(size: 11))
                        if showSchedule {
                            DatePicker("Start", selection: $scheduleDate, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                            Text("Keep Still open and your Mac awake. Recording starts with the selected audio sources.")
                                .font(.system(size: 10)).foregroundStyle(muted)
                            Button("Set schedule") { model.schedule(title: title, at: scheduleDate); showSchedule = false }
                        }
                    }
                }
                if model.state == .recording, model.liveEnabled { livePreview }
            }
            .padding(22)
        }
        .scrollIndicators(.hidden)
    }

    private var livePreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(rule).frame(height: 1)
            Text("Live transcript").font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
            if model.liveIssue {
                Text("The preview had a problem. Still will transcribe the saved recording.")
                    .font(.system(size: 11)).foregroundStyle(coral)
            }
            if model.liveLines.isEmpty {
                Text("Waiting for speech. The preview updates about every ten seconds.")
                    .font(.system(size: 11)).foregroundStyle(muted)
            }
            ForEach(model.liveLines.suffix(6).reversed()) { line in
                HStack(alignment: .top, spacing: 8) {
                    Text(clockText(line.time)).font(.system(size: 10, design: .monospaced)).foregroundStyle(mint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(line.source).font(.system(size: 10, weight: .semibold)).foregroundStyle(muted)
                        Text(line.text).font(.system(size: 12))
                    }
                }
            }
        }
    }

    private func meter(_ level: Double) -> some View {
        let shape: [CGFloat] = [4, 8, 15, 7, 18, 27, 12, 22, 36, 19, 29, 13, 25, 16, 7, 12, 5]
        return HStack(spacing: 3) {
            ForEach(shape.indices, id: \.self) { i in
                Capsule()
                    .fill(mint.opacity(level > 0 ? 0.84 : 0.28))
                    .frame(width: 2, height: max(3, shape[i] * (level > 0 ? 0.35 + level : 0.47)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: level)
        .accessibilityHidden(true)
    }

    private func source(_ name: String, detail: String, icon: String, enabled: Binding<Bool>) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).foregroundStyle(mint).frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 12, weight: .semibold))
                Text(detail).font(.system(size: 10)).foregroundStyle(muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(name, isOn: enabled).labelsHidden()
                .toggleStyle(StillSwitch())
                .frame(width: 42, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, minHeight: 49, alignment: .leading)
    }

    private var meetingCalendar: some View {
        let calendar = Calendar.current
        let start = calendar.dateInterval(of: .month, for: calendarMonth)?.start ?? calendarMonth
        let days = calendar.range(of: .day, in: .month, for: start)?.count ?? 0
        let offset = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(start.formatted(.dateTime.month(.wide))).font(.system(size: 17, weight: .semibold))
                    Text(start.formatted(.dateTime.year())).font(.system(size: 11)).foregroundStyle(muted)
                }
                Spacer()
                Button { if let date = calendar.date(byAdding: .month, value: -1, to: start) { calendarMonth = date } } label: {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold)).frame(width: 27, height: 27)
                        .background(paper.opacity(0.07), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("Previous month")
                Button { if let date = calendar.date(byAdding: .month, value: 1, to: start) { calendarMonth = date } } label: {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).frame(width: 27, height: 27)
                        .background(paper.opacity(0.07), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("Next month")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 5) {
                ForEach(0..<7, id: \.self) { index in
                    Text(symbols[(index + calendar.firstWeekday - 1) % 7])
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(muted).frame(maxWidth: .infinity).frame(height: 24)
                }
                ForEach(0..<(offset + days), id: \.self) { index in
                    if index < offset {
                        Color.clear.frame(height: 28).accessibilityHidden(true)
                    } else if let date = calendar.date(byAdding: .day, value: index - offset, to: start) {
                        let selected = filterDate && calendar.isDate(date, inSameDayAs: selectedDate)
                        let today = calendar.isDateInToday(date)
                        let hasMeeting = model.meetings.contains { calendar.isDate($0.date, inSameDayAs: date) }
                        Button { selectedDate = date; filterDate = true } label: {
                            VStack(spacing: 1) {
                                Text("\(index - offset + 1)").font(.system(size: 11, weight: selected || today ? .semibold : .regular))
                                Circle().fill(hasMeeting ? (selected ? buttonText : mint) : .clear).frame(width: 3, height: 3)
                            }
                            .frame(maxWidth: .infinity).frame(height: 28)
                            .foregroundStyle(selected ? buttonText : paper)
                            .background(selected ? mint : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(today && !selected ? mint.opacity(0.65) : .clear))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(date.formatted(date: .complete, time: .omitted) + (hasMeeting ? ", has meetings" : ""))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private var widePanel: some View {
        VStack(spacing: 0) {
            banner
            if let meeting = model.current { detail(meeting) }
            else { wideLibrary }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ink)
        .clipShape(RoundedRectangle(cornerRadius: 24))
        .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(rule).allowsHitTesting(false) }
    }

    private var wideLibrary: some View {
        let allLines = model.meetings.flatMap { $0.transcript ?? [] }
        let topics = TranscriptInsights.topics(allLines)
        let speakers = Array(Set(model.meetings.flatMap { meeting in (meeting.transcript ?? []).map { meeting.speaker(for: $0) } })).sorted()
        let results = model.meetings.filter { meeting in
            let textMatch = query.isEmpty || meeting.title.localizedCaseInsensitiveContains(query)
                || meeting.notes.localizedCaseInsensitiveContains(query)
                || meeting.briefing?.summary.localizedCaseInsensitiveContains(query) == true || matchingLine(in: meeting) != nil
            let dateMatch = !filterDate || Calendar.current.isDate(meeting.date, inSameDayAs: selectedDate)
            let typeMatch = libraryFilter == "All" ||
                (libraryFilter == "Notes" && !meeting.notes.isEmpty) ||
                (libraryFilter == "Actions" && meeting.reviewItems.contains { $0.kind == .action && $0.status != .dismissed }) ||
                (libraryFilter == "Transcript" && !(meeting.transcript ?? []).isEmpty)
            let topicMatch = topicFilter == "All topics" || (meeting.transcript ?? []).contains { TranscriptInsights.words($0.text).contains(topicFilter) }
            let speakerMatch = speakerFilter == "All speakers" || (meeting.transcript ?? []).contains { meeting.speaker(for: $0) == speakerFilter }
            return (asking || textMatch) && dateMatch && typeMatch && topicMatch && speakerMatch
        }
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Meetings", systemImage: "waveform").font(.system(size: 19, weight: .semibold))
                Spacer()
                themeMenu
                iconButton("arrow.down.right.and.arrow.up.left", "Return to compact view", color: mint) { edge.setWide(false) }
            }
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(muted)
                TextField("Search meetings, notes, and transcripts", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button("Ask") { asking = true }.buttonStyle(.plain).foregroundStyle(mint)
                    iconButton("xmark.circle.fill", "Clear search") { query = ""; asking = false }
                }
            }
            .onChange(of: query) { _ in asking = false }
            .padding(13).background(paper.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            HStack(spacing: 5) {
                ForEach(["All", "Notes", "Actions", "Transcript"], id: \.self) { filter in
                    Button { libraryFilter = filter } label: {
                        Text(filter).font(.system(size: 12, weight: .medium)).padding(.horizontal, 13).padding(.vertical, 7)
                            .background(libraryFilter == filter ? paper.opacity(0.17) : .clear, in: Capsule())
                    }.buttonStyle(.plain)
                }
                Menu(topicFilter) {
                    Button("All topics") { topicFilter = "All topics" }
                    ForEach(topics, id: \.self) { topic in Button(topic) { topicFilter = topic } }
                }.menuStyle(.borderlessButton).fixedSize()
                Menu(speakerFilter) {
                    Button("All speakers") { speakerFilter = "All speakers" }
                    ForEach(speakers, id: \.self) { speaker in Button(speaker) { speakerFilter = speaker } }
                }.menuStyle(.borderlessButton).fixedSize()
                Spacer()
                Text("\(results.count) meetings").font(.system(size: 11)).foregroundStyle(muted)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    meetingCalendar
                    Button { filterDate = false } label: {
                        HStack { Label("All dates", systemImage: "calendar"); Spacer(); if !filterDate { Image(systemName: "checkmark") } }
                    }.buttonStyle(.plain).foregroundStyle(mint).padding(10)
                        .background(paper.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    Spacer(minLength: 0)
                }.padding(16).frame(width: 245).frame(maxHeight: .infinity)
                    .background(paper.opacity(0.04), in: RoundedRectangle(cornerRadius: 18))
                VStack(alignment: .leading, spacing: 12) {
                    HStack { Text("Timeline").font(.system(size: 14, weight: .semibold)); Spacer(); Text("Newest first").font(.system(size: 11)).foregroundStyle(muted) }
                    Divider()
                    if asking {
                        let passages = results.flatMap { meeting in TranscriptInsights.matches(query, lines: meeting.transcript ?? []).map { (meeting, $0) } }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Related passages").font(.system(size: 13, weight: .semibold))
                            Text("Local keyword matches. Check the source for context.").font(.system(size: 11)).foregroundStyle(muted)
                            if passages.isEmpty { Text("No matching passages found.").font(.system(size: 12)).foregroundStyle(muted) }
                            ForEach(Array(passages.prefix(5).enumerated()), id: \.offset) { _, pair in
                                Button { openMeeting(pair.0, at: pair.1) } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(pair.1.text).font(.system(size: 12)).lineLimit(3)
                                        Text("\(pair.0.title) · \(clockText(pair.1.time))").font(.system(size: 10)).foregroundStyle(mint)
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                }.buttonStyle(.plain)
                            }
                        }.padding(12).background(paper.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if results.isEmpty {
                        Text("No meetings found").foregroundStyle(muted).padding(.top, 20)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(results) { meeting in
                                    Button { openMeeting(meeting) } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 5) {
                                                Text(meeting.title).font(.system(size: 14, weight: .semibold))
                                                Text(meeting.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 11)).foregroundStyle(muted)
                                                if let line = matchingLine(in: meeting) { Text(line.text).font(.system(size: 11)).foregroundStyle(muted).lineLimit(2) }
                                            }
                                            Spacer()
                                            Text(clockText(meeting.duration)).font(.system(size: 11)).foregroundStyle(muted)
                                            Image(systemName: "arrow.up.right").foregroundStyle(muted)
                                        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                                            .background(paper.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(paper.opacity(0.04), in: RoundedRectangle(cornerRadius: 18))
            }
        }.padding(24)
    }

    private var libraryPage: some View {
        Group {
            if let meeting = model.current { detail(meeting) }
            else {
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Text("Recordings").font(.system(size: 24, design: .serif)).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button { model.selected = nil; edge.setWide(true) } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                        }.buttonStyle(.plain).foregroundStyle(mint)
                            .help("Expand Meetings").accessibilityLabel("Expand Meetings")
                    }
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(muted)
                        TextField("Search meetings", text: $query).textFieldStyle(.plain)
                        if !query.isEmpty { iconButton("xmark.circle.fill", "Clear search") { query = "" } }
                    }
                    .font(.system(size: 12))
                    .padding(.horizontal, 10).frame(height: 36)
                    .background(paper.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    let results = model.meetings.filter { meeting in
                        query.isEmpty || meeting.title.localizedCaseInsensitiveContains(query) || meeting.notes.localizedCaseInsensitiveContains(query)
                            || meeting.briefing?.summary.localizedCaseInsensitiveContains(query) == true || matchingLine(in: meeting) != nil
                    }
                    if results.isEmpty {
                        Spacer()
                        VStack(spacing: 8) {
                            Image(systemName: query.isEmpty ? "waveform" : "magnifyingglass").font(.system(size: 24)).foregroundStyle(mint)
                            Text(query.isEmpty ? "No recordings yet" : "No matches").font(.system(size: 15, weight: .medium))
                            Text(query.isEmpty ? "Record a meeting or import an audio file." : "Try a different search.")
                                .font(.system(size: 11)).foregroundStyle(muted)
                        }.frame(maxWidth: .infinity)
                        Spacer()
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(results) { meeting in
                                    Button { openMeeting(meeting) } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: "waveform").foregroundStyle(mint).frame(width: 21)
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(meeting.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                                Text(meeting.date.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 10)).foregroundStyle(muted)
                                            }
                                            Spacer()
                                            Text(clockText(meeting.duration)).font(.system(size: 11, design: .monospaced)).foregroundStyle(muted)
                                        }.padding(.vertical, 11).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    if let line = matchingLine(in: meeting) {
                                        Button { openMeeting(meeting, at: line) } label: {
                                            Label("\(clockText(line.time))  \(line.text)", systemImage: "text.quote")
                                                .font(.system(size: 11)).foregroundStyle(mint)
                                                .lineLimit(2).padding(.bottom, 10)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }.buttonStyle(.plain)
                                    }
                                    Rectangle().fill(rule).frame(height: 1)
                                }
                            }
                        }.scrollIndicators(.hidden)
                    }
                }.padding(22)
            }
        }
    }

    private func matchingLine(in meeting: Meeting) -> Line? {
        guard !query.isEmpty else { return nil }
        return meeting.transcript?.first {
            $0.text.localizedCaseInsensitiveContains(query) || meeting.speaker(for: $0).localizedCaseInsensitiveContains(query)
        }
    }

    private func openMeeting(_ meeting: Meeting, at line: Line? = nil) {
        focusLine = line?.id
        spot.notesOffset = 0
        spot.line = nil
        spot.focusPending = line != nil
        spot.restored = false
        detailMode = line == nil ? .notes : .transcript
        finding = false
        findText = ""
        showAllSuggestions = false
        model.selected = meeting.id
        model.page = .library
    }

    private var agendaPage: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Agenda").font(.system(size: 24, design: .serif)).accessibilityAddTraits(.isHeader)
            if !agenda.connected {
                Text(agenda.issue ?? "Read upcoming events from Calendar on this Mac.")
                    .font(.system(size: 12)).foregroundStyle(muted)
                primary(agenda.requesting ? "Waiting for Calendar…" : "Connect Calendar", icon: "calendar", tint: mint) {
                    Task { await agenda.connect() }
                }.disabled(agenda.requesting)
            } else {
                TimelineView(.periodic(from: .now, by: 5)) { timeline in
                    let events = agenda.events.filter { $0.end > timeline.date }
                    if let next = events.first {
                        let seconds = next.start.timeIntervalSince(timeline.date)
                        VStack(alignment: .leading, spacing: 7) {
                            Text(seconds <= 0 ? "IN PROGRESS" : "UP NEXT").tracking(2)
                                .font(.system(size: 10, weight: .semibold)).foregroundStyle(mint)
                            Text(next.title).font(.system(size: 19, design: .serif))
                            Text(seconds > 0 && seconds <= 3600 ? "Starts in \(clockText(seconds))" : next.start.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 11, design: .monospaced)).foregroundStyle(muted)
                            Button { prepareRecording(next) } label: { Label("Set up recording", systemImage: "record.circle") }
                                .buttonStyle(.plain).foregroundStyle(mint).font(.system(size: 12, weight: .medium))
                                .disabled(model.state != .idle)
                        }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                            .background(surface, in: RoundedRectangle(cornerRadius: 10))
                        if events.count > 1 {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(events.dropFirst()) { event in
                                        Button { prepareRecording(event) } label: {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(event.title).font(.system(size: 12, weight: .semibold))
                                                Text(event.start.formatted(date: .abbreviated, time: .shortened))
                                                    .font(.system(size: 10)).foregroundStyle(muted)
                                            }.padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                        }.buttonStyle(.plain).disabled(model.state != .idle)
                                        Rectangle().fill(rule).frame(height: 1)
                                    }
                                }
                            }.scrollIndicators(.hidden)
                        }
                    } else {
                        Text("No timed events in the next seven days.").font(.system(size: 12)).foregroundStyle(muted)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(22)
        .onAppear { agenda.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged).receive(on: DispatchQueue.main)) { _ in agenda.refresh() }
    }

    private func prepareRecording(_ event: Agenda.Event) {
        title = event.title
        model.page = .record
    }

    private var followUpsPage: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Follow-ups").font(.system(size: 24, design: .serif)).accessibilityAddTraits(.isHeader)
            if model.followUps.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle").font(.system(size: 24)).foregroundStyle(mint)
                    Text("No actions yet").font(.system(size: 15, weight: .medium))
                    Text("Keep an action in a meeting to see it here.").font(.system(size: 11)).foregroundStyle(muted)
                }.frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(model.followUps, id: \.id) { entry in
                            VStack(alignment: .leading, spacing: 5) {
                                Button { openMeeting(entry.meeting, at: entry.item.line) } label: {
                                    Label(entry.meeting.title, systemImage: "arrow.up.right").font(.system(size: 11))
                                }.buttonStyle(.plain).foregroundStyle(mint)
                                reviewRow(entry.item, meeting: entry.meeting)
                            }
                            Rectangle().fill(rule).frame(height: 1)
                        }
                    }
                }.scrollIndicators(.hidden)
            }
        }.padding(22)
    }

    private func detail(_ meeting: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if edge.wide { backButton }
            HStack(spacing: 4) {
                TextField("Meeting name", text: Binding(get: { meeting.title }, set: { value in model.edit(meeting.id) { $0.title = value } }))
                    .font(.system(size: 22, design: .serif)).textFieldStyle(.plain)
                iconButton("arrow.up.left.and.arrow.down.right", "Fit recording to screen", color: mint) {
                    edge.setWide(true, fillScreen: true)
                }
                if edge.wide {
                    iconButton("arrow.down.right.and.arrow.up.left", "Return to compact view", color: mint) {
                        edge.setWide(false)
                    }
                }
                Menu {
                    Button("Copy as text") { model.copy(meeting) }
                    Button("Copy as Markdown") { model.copy(meeting, markdown: true) }
                    Divider()
                    Button("Export as Markdown…") { model.export(meeting, markdown: true) }
                    Button("Export as text…") { model.export(meeting) }
                    if meeting.audioRemoved != true {
                        Menu("Export audio") {
                            ForEach(meeting.tracks) { track in
                                Button(track.name) { model.exportAudio(track, from: meeting) }
                            }
                        }
                        Button(meeting.transcript == nil ? "Transcribe audio" : "Regenerate transcript…") {
                            if meeting.transcript == nil { model.transcribe(meeting) }
                            else { regenerating = meeting }
                        }.disabled(model.transcribing.contains(meeting.id))
                        Button("Delete audio, keep notes…", role: .destructive) { removingAudio = meeting }.disabled(model.transcribing.contains(meeting.id))
                    }
                    Button("Delete meeting…", role: .destructive) { deleting = meeting }.disabled(model.transcribing.contains(meeting.id))
                } label: { Image(systemName: "ellipsis.circle").foregroundStyle(muted) }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Meeting actions")
            }
            Text(meeting.date.formatted(date: .abbreviated, time: .shortened))
                .font(.system(size: 11)).foregroundStyle(muted)
            if model.transcribing.contains(meeting.id) {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text(meeting.transcript == nil ? "Transcribing on this Mac…" : "Regenerating transcript on this Mac…")
                }.font(.system(size: 11)).foregroundStyle(muted)
            }
            if meeting.audioRemoved == true {
                Label("Audio deleted · Notes and transcript kept", systemImage: "doc.text")
                    .font(.system(size: 11)).foregroundStyle(muted)
            } else { PlayerBar(model: model, meeting: meeting) }
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(DetailMode.allCases, id: \.self) { mode in
                        Button { detailMode = mode } label: {
                            Text(mode.rawValue)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(detailMode == mode ? paper : muted)
                                .padding(.horizontal, 13).padding(.vertical, 7)
                                .background(detailMode == mode ? paper.opacity(0.12) : .clear, in: Capsule())
                        }.buttonStyle(.plain)
                    }
                }
                .padding(3).background(paper.opacity(0.045), in: Capsule())
                if !finding { Spacer() }
                if finding { findBar(meeting) }
                else if meeting.transcript?.isEmpty == false {
                    iconButton("magnifyingglass", "Find in transcript (⌘F)", color: mint) { startFinding() }
                        .keyboardShortcut("f")
                }
            }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        if detailMode == .notes { meetingNotes(meeting) }
                        else { transcript(meeting) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.hidden)
                .scrollPosition($notesPosition)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                    if spot.restored, detailMode == .notes { spot.notesOffset = y }
                }
                .onScrollTargetVisibilityChange(idType: String.self) { ids in
                    guard spot.restored, detailMode == .transcript else { return }
                    let visible = Set(ids)
                    if let line = meeting.transcript?.first(where: { visible.contains($0.id) }) { spot.line = line.id }
                }
                .task {
                    // Let the panel finish resizing before restoring the position.
                    try? await Task.sleep(for: .milliseconds(50))
                    guard !Task.isCancelled else { return }
                    if detailMode == .notes { notesPosition.scrollTo(y: spot.notesOffset) }
                    else if spot.focusPending, let focusLine { scroll.scrollTo(focusLine, anchor: .center) }
                    else if let line = spot.line { scroll.scrollTo(line, anchor: .top) }
                    spot.focusPending = false
                    try? await Task.sleep(for: .milliseconds(50))
                    if !Task.isCancelled { spot.restored = true }
                }
                .onChange(of: focusLine) { _, line in
                    if let line, detailMode == .transcript { scroll.scrollTo(line, anchor: .center) }
                }
                .onDisappear { spot.restored = false }
                .id(detailMode)
            }
        }.padding(.horizontal, 22).padding(.vertical, 15)
    }

    private func startFinding() {
        detailMode = .transcript
        finding = true
        findFocused = true
    }

    private func findMatches(in meeting: Meeting) -> [String] {
        guard finding, !findText.isEmpty else { return [] }
        return (meeting.transcript ?? []).filter { $0.text.range(of: findText, options: Self.findOptions) != nil }.map(\.id)
    }

    private static let findOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    private func findBar(_ meeting: Meeting) -> some View {
        let matches = findMatches(in: meeting)
        let index = focusLine.flatMap { matches.firstIndex(of: $0) }
        func move(_ step: Int) {
            guard !matches.isEmpty else { return }
            detailMode = .transcript
            focusLine = matches[((index ?? (step > 0 ? -1 : 0)) + step + matches.count) % matches.count]
        }
        return HStack(spacing: 2) {
            TextField("Find in transcript", text: $findText).textFieldStyle(.plain).font(.system(size: 12))
                .focused($findFocused)
                .onSubmit { move(1); findFocused = true }
                .onAppear { findFocused = true }
                .onChange(of: findText) {
                    detailMode = .transcript
                    focusLine = findMatches(in: meeting).first
                }
            if !findText.isEmpty {
                Text(matches.isEmpty ? "None" : "\((index ?? 0) + 1)/\(matches.count)")
                    .font(.system(size: 10)).monospacedDigit().foregroundStyle(muted).fixedSize()
                    .accessibilityLabel(matches.isEmpty ? "No matches" : "Match \((index ?? 0) + 1) of \(matches.count)")
                iconButton("chevron.up", "Previous match") { move(-1) }.disabled(matches.isEmpty)
                iconButton("chevron.down", "Next match") { move(1) }.disabled(matches.isEmpty)
            }
            iconButton("xmark", "Close search") { finding = false; findText = ""; focusLine = nil }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.leading, 10).padding(.trailing, 2).frame(height: 32)
        .background(paper.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private func highlighted(_ text: String) -> AttributedString {
        var result = AttributedString()
        var rest = text[...]
        while finding, !findText.isEmpty, let range = rest.range(of: findText, options: Self.findOptions), !range.isEmpty {
            result += AttributedString(rest[..<range.lowerBound])
            var match = AttributedString(rest[range])
            match.backgroundColor = Color.yellow.opacity(0.4)
            result += match
            rest = rest[range.upperBound...]
        }
        return result + AttributedString(rest)
    }

    private func meetingNotes(_ meeting: Meeting) -> some View {
        let items = meeting.reviewItems.filter { $0.status != .dismissed }
        let kept = items.filter { $0.status != .suggested }
        let suggested = items.filter { $0.status == .suggested }
        let suggestedActions = suggested.filter { $0.kind == .action }
        let suggestedDecisions = suggested.filter { $0.kind == .decision }
        let limit = showAllSuggestions ? Int.max : 3
        let hidden = max(0, suggestedActions.count - limit) + max(0, suggestedDecisions.count - limit)
        return VStack(alignment: .leading, spacing: 11) {
            if let lines = meeting.transcript, !lines.isEmpty {
                if let briefing = meeting.briefing {
                    sectionTitle("SUMMARY")
                    Text(briefing.summary).font(.system(size: 13)).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                HStack {
                    if model.briefingMeeting == meeting.id {
                        ProgressView().controlSize(.small)
                        Text("Generating on this Mac…").foregroundStyle(muted)
                        Spacer()
                        Button("Cancel") { model.cancelBriefing() }.buttonStyle(.plain).foregroundStyle(mint)
                    } else {
                        Button { model.generateBriefing(meeting) } label: {
                            Label(meeting.briefing == nil ? "Generate summary and actions" : "Regenerate summary and actions", systemImage: "sparkles")
                        }.buttonStyle(.plain).foregroundStyle(mint)
                            .disabled(model.briefingMeeting != nil || model.transcribing.contains(meeting.id))
                    }
                }.font(.system(size: 11, weight: .medium))
            }
            if model.transcribing.contains(meeting.id) {
                Text("Suggestions appear after transcription.").font(.system(size: 11)).foregroundStyle(muted)
            } else if items.isEmpty {
                Text("Use a passage’s menu in Transcript to add a decision or action.")
                    .font(.system(size: 11)).foregroundStyle(muted)
            }
            reviewSection("ACTION ITEMS", kept.filter { $0.kind == .action }, meeting: meeting)
            reviewSection("DECISIONS", kept.filter { $0.kind == .decision }, meeting: meeting)
            reviewSection("SUGGESTED ACTIONS", Array(suggestedActions.prefix(limit)), meeting: meeting)
            reviewSection("SUGGESTED DECISIONS", Array(suggestedDecisions.prefix(limit)), meeting: meeting)
            if hidden > 0 {
                Button("Show \(hidden) more suggestion\(hidden == 1 ? "" : "s")") { showAllSuggestions = true }
                    .buttonStyle(.plain).foregroundStyle(mint).font(.system(size: 11, weight: .medium))
            }
            sectionTitle("YOUR NOTES")
            TextEditor(text: Binding(get: { meeting.notes }, set: { value in model.edit(meeting.id) { $0.notes = value } }))
                .font(.system(size: 13)).scrollContentBackground(.hidden)
                .frame(minHeight: 73)
                .padding(8)
                .background(paper.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(muted.opacity(0.45)).allowsHitTesting(false) }
                .accessibilityLabel("Meeting notes")
            let highlights = meeting.briefing == nil ? TranscriptInsights.summary(meeting.transcript ?? []) : []
            if !highlights.isEmpty {
                sectionTitle("SELECTED PASSAGES")
                ForEach(highlights) { line in
                    HStack(alignment: .firstTextBaseline) {
                        Text(line.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Spacer()
                        Button { model.play(meeting, from: line.time) } label: {
                            Text(clockText(line.time)).font(.system(size: 11)).monospacedDigit().foregroundStyle(mint)
                        }.buttonStyle(.plain).help("Play from \(clockText(line.time))").disabled(meeting.audioRemoved == true)
                    }.font(.system(size: 13))
                }
            }
            if !meeting.marks.isEmpty {
                sectionTitle("MARKS")
                ScrollView(.horizontal) {
                    HStack(spacing: 14) { ForEach(Array(meeting.marks.enumerated()), id: \.offset) { _, mark in
                        Button { model.play(meeting, from: mark) } label: { Label(clockText(mark), systemImage: "bookmark").monospacedDigit() }
                            .buttonStyle(.plain).foregroundStyle(mint).disabled(meeting.audioRemoved == true)
                    } }.font(.system(size: 11, weight: .medium))
                }.scrollIndicators(.hidden)
            }
        }.padding(.bottom, 12)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 9, weight: .semibold)).tracking(1.4)
            .foregroundStyle(muted).padding(.top, 8).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func reviewSection(_ title: String, _ items: [ReviewItem], meeting: Meeting) -> some View {
        if !items.isEmpty {
            sectionTitle(title)
            ForEach(items) { item in reviewRow(item, meeting: meeting) }
        }
    }

    private func reviewRow(_ item: ReviewItem, meeting: Meeting) -> some View {
        ReviewRow(model: model, item: item, meeting: meeting,
                  openPassage: { openMeeting(meeting, at: item.line) }, setDue: { setDue($0, item: item, meeting: meeting) })
    }

    private func setDue(_ days: Int?, item: ReviewItem, meeting: Meeting) {
        let today = Calendar.current.startOfDay(for: .now)
        let due = days.flatMap { Calendar.current.date(byAdding: .day, value: $0, to: today) }
        model.review(item, in: meeting, status: item.status, due: due, changeDue: true)
    }

    private func transcript(_ meeting: Meeting) -> some View {
        Group {
            if model.transcribing.contains(meeting.id) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Transcribing on this Mac…")
                }.font(.system(size: 11)).foregroundStyle(muted)
            } else if let lines = meeting.transcript, !lines.isEmpty {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(lines) { line in
                        HStack(alignment: .top, spacing: 10) {
                            Button { model.play(meeting, from: line.time) } label: {
                                Text(clockText(line.time)).font(.system(size: 10, design: .monospaced)).foregroundStyle(mint)
                            }.buttonStyle(.plain).help("Play from \(clockText(line.time))")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(meeting.speaker(for: line)).font(.system(size: 10, weight: .semibold)).foregroundStyle(muted)
                                Text(highlighted(line.text)).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                            Spacer(minLength: 0)
                            Menu {
                                Button("Correct text…") { correctedText = line.text; correcting = line }
                                Button("Name speaker…") {
                                    speakerName = meeting.speakerNames?[line.id] ?? ""
                                    naming = line
                                }
                                Button("Keep as a decision") { keep(.decision, line: line, meeting: meeting) }
                                Button("Keep as an action") { keep(.action, line: line, meeting: meeting) }
                            } label: { Image(systemName: "ellipsis").foregroundStyle(muted) }
                            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Transcript passage options")
                        }
                        .padding(6)
                        .background(line.id == focusLine ? mint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .id(line.id)
                    }
                }.scrollTargetLayout()
            } else {
                Text(meeting.transcript == nil ? "Choose Transcribe audio in the meeting menu." : "Still found no speech.")
                    .font(.system(size: 11)).foregroundStyle(muted)
            }
        }
    }

    private func keep(_ kind: ReviewItem.Kind, line: Line, meeting: Meeting) {
        let new = ReviewItem(kind: kind, line: line)
        let item = meeting.reviewItems.first { $0.id == new.id } ?? new
        model.review(item, in: meeting, status: item.status == .done ? .done : .kept)
    }

    private func iconButton(_ symbol: String, _ label: String, color: Color = muted, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(color)
                .frame(width: 25, height: 25).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    private func primary(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(buttonText)
                .frame(maxWidth: .infinity).frame(height: 42)
                .background(tint, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .modifier(DimWhenDisabled())
    }
}

private struct ReviewRow: View {
    @ObservedObject var model: Library
    let item: ReviewItem
    let meeting: Meeting
    let openPassage: () -> Void
    let setDue: (Int?) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            if item.kind == .action, item.status != .suggested {
                Button { model.review(item, in: meeting, status: item.status == .done ? .kept : .done) } label: {
                    Image(systemName: item.status == .done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15)).foregroundStyle(mint).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .help(item.status == .done ? "Reopen" : "Mark done")
                    .accessibilityLabel(item.status == .done ? "Reopen action" : "Mark action done")
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(item.text).font(.system(size: 13)).lineSpacing(2)
                    .strikethrough(item.status == .done).foregroundStyle(item.status == .done ? muted : paper)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                HStack(spacing: 11) {
                    Button { model.play(meeting, from: item.line.time) } label: { Text(clockText(item.line.time)).monospacedDigit() }
                        .buttonStyle(.plain).foregroundStyle(mint).disabled(meeting.audioRemoved == true)
                        .help("Play from \(clockText(item.line.time))")
                    if let due = item.due { Text("Due \(due.formatted(.dateTime.month(.abbreviated).day()))").foregroundStyle(muted) }
                    if item.text != item.line.text, meeting.transcript?.contains(item.line) == true {
                        Button("View passage", action: openPassage).buttonStyle(.plain).foregroundStyle(mint)
                            .opacity(hovering ? 1 : 0.55)
                    }
                    Spacer(minLength: 0)
                    if item.status == .suggested {
                        Button("Dismiss") { model.review(item, in: meeting, status: .dismissed) }.buttonStyle(.plain).foregroundStyle(muted)
                        Button("Keep") { model.review(item, in: meeting, status: .kept) }.buttonStyle(.plain).foregroundStyle(mint)
                    }
                }.font(.system(size: 11, weight: .medium))
            }.frame(maxWidth: .infinity, alignment: .leading)
            if item.status != .suggested {
                Menu {
                    if item.kind == .action {
                        Button("Due today") { setDue(0) }
                        Button("Due tomorrow") { setDue(1) }
                        Button("Due in one week") { setDue(7) }
                        if item.due != nil { Button("Clear due date") { setDue(nil) } }
                        Divider()
                    }
                    Button("Remove \(item.kind.label.lowercased())") { model.review(item, in: meeting, status: .dismissed) }
                } label: { Image(systemName: "ellipsis").foregroundStyle(muted) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .opacity(hovering ? 1 : 0.4).accessibilityLabel("\(item.kind.label) options")
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

private struct PlayerBar: View {
    @ObservedObject var model: Library
    let meeting: Meeting
    @State private var scrub: Double?
    @State private var hover: Double?

    private struct Segment { let start: Double, end: Double, microphone: Bool }

    // Transcript lines have no end time, so estimate one from the word count.
    private var segments: [Segment] {
        var next: [String: Double] = [:]
        return (meeting.transcript ?? []).reversed().map { line in
            let spoken = max(2, Double(line.text.split(separator: " ").count) * 0.4)
            let end = min(line.time + spoken, next[line.source] ?? meeting.duration)
            next[line.source] = line.time
            return Segment(start: line.time, end: end, microphone: line.source == "Microphone")
        }
    }

    var body: some View {
        let segments = segments
        let playing = model.playback == meeting.id
        TimelineView(.periodic(from: .now, by: playing ? 0.2 : 60)) { _ in
            let position = scrub ?? model.position(in: meeting)
            VStack(spacing: 5) {
                track(segments, position: position)
                HStack(spacing: 4) {
                    Text("\(clockText(position)) / \(clockText(meeting.duration))").monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    button("gobackward.15", "Back 15 seconds") { model.seek(meeting, to: position - 15) }
                    button(playing ? "pause.fill" : "play.fill", playing ? "Pause" : "Play", size: 17) {
                        if playing { model.pause(meeting) } else { model.play(meeting, from: position) }
                    }
                    button("goforward.15", "Forward 15 seconds") { model.seek(meeting, to: position + 15) }
                    caption.frame(maxWidth: .infinity, alignment: .trailing)
                }.font(.system(size: 11)).foregroundStyle(muted)
            }
        }
        .disabled(model.state != .idle)
    }

    @ViewBuilder private var caption: some View {
        if let hover {
            let line = meeting.transcript?.last { $0.time <= hover }
            Text([clockText(hover), line.map(meeting.speaker)].compactMap { $0 }.joined(separator: " · ")).monospacedDigit().lineLimit(1)
        } else {
            HStack(spacing: 5) {
                Circle().fill(mint).frame(width: 6, height: 6); Text("Mic")
                Circle().fill(plum).frame(width: 6, height: 6).padding(.leading, 4); Text("Mac")
            }.accessibilityHidden(true)
        }
    }

    private func track(_ segments: [Segment], position: Double) -> some View {
        let duration = max(0.01, meeting.duration)
        return GeometryReader { area in
            let width = area.size.width
            let time = { (x: CGFloat) -> Double in min(max(0, x / max(1, width)), 1) * duration }
            Canvas { context, size in
                func x(_ time: Double) -> CGFloat { min(max(0, time / duration), 1) * size.width }
                func draw(_ context: GraphicsContext) {
                    for lane in [4.0, 14.0] {
                        context.fill(Path(roundedRect: CGRect(x: 0, y: lane + 3, width: size.width, height: 2), cornerRadius: 1), with: .color(paper.opacity(0.14)))
                    }
                    for segment in segments {
                        let rect = CGRect(x: x(segment.start), y: segment.microphone ? 4 : 14, width: max(1.5, x(segment.end) - x(segment.start)), height: 8)
                        context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(segment.microphone ? mint : plum))
                    }
                }
                var rest = context
                rest.opacity = position > 0 ? 0.45 : 0.8
                draw(rest)
                var played = context
                played.clip(to: Path(CGRect(x: 0, y: 0, width: x(position), height: size.height)))
                draw(played)
                for mark in meeting.marks {
                    context.fill(Path(ellipseIn: CGRect(x: x(mark) - 2, y: 24, width: 4, height: 4)), with: .color(coral))
                }
                context.fill(Path(roundedRect: CGRect(x: min(max(0, x(position) - 1), size.width - 2), y: 0, width: 2, height: 26), cornerRadius: 1), with: .color(paper))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { scrub = time($0.location.x) }
                .onEnded { model.seek(meeting, to: time($0.location.x)); scrub = nil })
            .onContinuousHover { phase in
                if case let .active(point) = phase { hover = time(point.x) } else { hover = nil }
            }
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(clockText(position)) of \(clockText(meeting.duration))")
        .accessibilityAdjustableAction { direction in
            model.seek(meeting, to: position + (direction == .increment ? 15 : -15))
        }
    }

    private func button(_ symbol: String, _ label: String, size: CGFloat = 13, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .medium)).foregroundStyle(mint)
                .frame(width: 30, height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

private struct DimWhenDisabled: ViewModifier {
    @Environment(\.isEnabled) var isEnabled
    func body(content: Content) -> some View { content.opacity(isEnabled ? 1 : 0.48) }
}

private struct ResizeGrip: NSViewRepresentable {
    let resize: (NSPoint?) -> Void

    func makeNSView(context: Context) -> GripView {
        let view = GripView()
        view.toolTip = "Drag to resize"
        return view
    }

    func updateNSView(_ view: GripView, context: Context) { view.resize = resize }

    final class GripView: NSView {
        var resize: ((NSPoint?) -> Void)?

        override func mouseDown(with event: NSEvent) { resizeAtEvent(event) }
        override func mouseDragged(with event: NSEvent) { resizeAtEvent(event) }
        override func mouseUp(with event: NSEvent) { resize?(nil) }

        private func resizeAtEvent(_ event: NSEvent) {
            if let window { resize?(window.convertPoint(toScreen: event.locationInWindow)) }
        }
    }
}

final class EdgePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class StillDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = Library()
    private let edge = EdgeState()
    private var panel: EdgePanel!
    private var status: NSStatusItem!
    private var screen: NSScreen?
    private var wideSize = NSSize(width: 920, height: 650)
    private var resizeStart: (mouse: NSPoint, frame: NSRect)?
    private var targetScreen: NSScreen? {
        screen.flatMap { NSScreen.screens.contains($0) ? $0 : nil } ?? NSScreen.main
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = EdgePanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.delegate = self
        panel.title = "Still"
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        let hostingView = NSHostingView(rootView: StillView(model: model, edge: edge))
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        edge.resize = { [weak self] fillScreen in self?.layout(animate: true, fillScreen: fillScreen) }
        edge.resizeFromCorner = { [weak self] location in self?.resizeFromCorner(to: location) }
        screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Still")
        let menu = NSMenu()
        let show = NSMenuItem(title: "Show Still", action: #selector(showPanel), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Still", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
        layout(animate: false)
        panel.orderFrontRegardless()
        if !UserDefaults.standard.bool(forKey: "OpenedBefore") {
            UserDefaults.standard.set(true, forKey: "OpenedBefore")
            showPanel()
        }
        #if DEBUG
        if CommandLine.arguments.contains("--smoke-test") { Task { await model.smokeTest() } }
        #endif
    }

    @objc private func showPanel() {
        screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        edge.setExpanded(true)
    }

    private func layout(animate: Bool, fillScreen: Bool = false) {
        guard let screen = targetScreen else { return }
        let bounds = screen.visibleFrame
        resizeStart = nil
        // The wide window behaves like a normal app window, so other apps can cover it.
        panel.level = edge.wide ? .normal : .floating
        let frame: NSRect
        if edge.wide {
            panel.styleMask.insert(.resizable)
            if fillScreen { wideSize = bounds.size }
            let size = clampedWideSize(wideSize, within: bounds.size)
            frame = NSRect(x: bounds.maxX - size.width, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        } else {
            panel.styleMask.remove(.resizable)
            let width: CGFloat = edge.expanded ? min(460, bounds.width) : 56
            let height = edge.expanded ? min(625, bounds.height - 24) : RailLayout.height
            frame = NSRect(x: screen.frame.maxX - width, y: bounds.midY - height / 2, width: width, height: height)
        }
        panel.setFrame(frame, display: true, animate: animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if edge.expanded {
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    private func resizeFromCorner(to location: NSPoint?) {
        guard let location, let bounds = targetScreen?.visibleFrame else {
            resizeStart = nil
            return
        }
        let start = resizeStart ?? (mouse: location, frame: panel.frame)
        resizeStart = start
        let proposed = NSSize(width: start.frame.width + start.mouse.x - location.x,
                              height: start.frame.height + start.mouse.y - location.y)
        let limits = NSSize(width: start.frame.maxX - bounds.minX, height: start.frame.maxY - bounds.minY)
        let size = clampedWideSize(proposed, within: limits)
        panel.setFrame(NSRect(x: start.frame.maxX - size.width, y: start.frame.maxY - size.height,
                              width: size.width, height: size.height), display: true)
        wideSize = panel.frame.size
    }

    private func clampedWideSize(_ size: NSSize, within limit: NSSize) -> NSSize {
        NSSize(width: min(max(660, size.width), limit.width), height: min(max(460, size.height), limit.height))
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard edge.wide, let bounds = targetScreen?.visibleFrame else { return frameSize }
        return clampedWideSize(frameSize, within: bounds.size)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if edge.wide { wideSize = panel.frame.size }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard edge.expanded, !edge.wide, !edge.pinned, !model.busy, panel.attachedSheet == nil else { return }
        edge.setExpanded(false)
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) { layout(animate: false) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.flushEdits()
        guard model.busy else { return .terminateNow }
        showPanel()
        if model.state == .idle { model.quitWhenDone = true }
        else { model.notice = "Stop and save the recording before you quit Still." }
        return .terminateCancel
    }
}

@main
struct Still {
    static func main() {
        let app = NSApplication.shared
        let delegate = StillDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)

        let mainMenu = NSMenu()
        mainMenu.addItem(NSMenuItem())
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        app.mainMenu = mainMenu

        withExtendedLifetime(delegate) { app.run() }
    }
}
