#if os(iOS)
  import AppIntents
  import SwiftUI
  import WidgetKit

  @main struct PhoneGlances: WidgetBundle {
    var body: some Widget {
      TimerWidget()
      LeaveWidget()
      LoadWidget()
      AddWidget()
      TodayWidget()
      WeekWidget()
      DayWidget()
      ProjectWidget()
      TimerLiveActivity()
    }
  }

  // MARK: Timer

  struct TimerWidget: Widget {
    var body: some WidgetConfiguration {
      StaticConfiguration(kind: "timer", provider: PlanProvider(topic: .timer, step: 60)) { entry in
        TimerGlance(entry: entry).onBlack().widgetURL(PlanLink.focus.url)
      }.configurationDisplayName("Timer")
        .description("The task in focus. Shows what is next when nothing is running.")
        .supportedFamilies([
          .systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular,
        ])
    }
  }
  private struct TimerGlance: View {
    @Environment(\.widgetFamily) private var family
    let entry: PlanEntry
    private var store: Store { entry.store }
    var body: some View {
      Group {
        switch family {
        case .accessoryCircular: circle
        case .accessoryRectangular: wide
        case .systemMedium: medium
        default: small
        }
      }.containerBackground(for: .widget) {
        if family == .accessoryCircular || family == .accessoryRectangular {
          AccessoryWidgetBackground()
        } else {
          KP.canvas
        }
      }
    }
    private var caption: some View {
      Text(store.focusCaption).fontWeight(store.running ? .regular : .semibold)
        .foregroundStyle(store.running ? KP.secondary : KP.warning)
    }
    @ViewBuilder private var small: some View {
      if let task = store.current {
        VStack(alignment: .leading, spacing: 2) {
          TimerButton(entry: entry, size: 62)
          Spacer(minLength: 0)
          CountdownText(entry: entry).font(.system(size: 24, weight: .semibold)).monospacedDigit()
          caption.font(.system(size: 12))
          Text(task.title).font(.system(size: 12)).foregroundStyle(store.color(task).ink)
            .lineLimit(1)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      } else {
        UpNext(store: store)
      }
    }
    @ViewBuilder private var medium: some View {
      if let task = store.current {
        VStack(spacing: 12) {
          HStack(spacing: 16) {
            TimerButton(entry: entry, size: 80)
            VStack(alignment: .leading, spacing: 2) {
              Text(task.title).font(.system(size: 14)).foregroundStyle(store.color(task).ink)
                .lineLimit(1)
              CountdownText(entry: entry).font(.system(size: 34, weight: .bold)).monospacedDigit()
              caption.font(.system(size: 13))
            }.frame(maxWidth: .infinity, alignment: .leading)
          }
          if let next = store.nextEvent?.event ?? nil {
            line(next.title, store.leaveLabel(next), store.color(next).ink)
          } else if let next = store.next {
            line(next.label, KP.time(next.start), store.color(next).ink)
          }
        }
      } else {
        UpNext(store: store)
      }
    }
    private func line(_ title: String, _ detail: String, _ color: Color) -> some View {
      HStack(spacing: 8) {
        Circle().fill(color).frame(width: 8, height: 8)
        Text(title).lineLimit(1)
        Spacer(minLength: 4)
        Text(detail).foregroundStyle(KP.secondary)
      }.font(.system(size: 13)).padding(.horizontal, 12).frame(height: 34)
        .background(KP.raised, in: RoundedRectangle(cornerRadius: 10))
    }
    private var circle: some View {
      ZStack {
        if store.current == nil {
          Image(systemName: "timer").font(.title2)
        } else {
          CountdownRing(
            range: entry.timerRange, fraction: store.fraction, color: .primary,
            track: .primary.opacity(0.25), width: 5)
          Text("\(max(0, Int(ceil(store.remaining / 60))))").font(.system(size: 20, weight: .semibold))
        }
      }.accessibilityElement(children: .ignore)
        .accessibilityLabel(store.current == nil ? "No timer running" : store.timerText + " left")
    }
    private var wide: some View {
      VStack(alignment: .leading, spacing: 1) {
        if let task = store.current {
          Text(task.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
          CountdownText(entry: entry).font(.system(size: 22, weight: .semibold)).monospacedDigit()
          if let range = entry.timerRange, store.remaining > 0 {
            ProgressView(timerInterval: range, countsDown: false) {
              EmptyView()
            } currentValueLabel: {
              EmptyView()
            }
          } else {
            ProgressView(value: 1 - store.fraction)
          }
        } else if let next = store.nextItems.compactMap(store.taskToStart).first {
          Text("Up next").font(.system(size: 13)).foregroundStyle(.secondary)
          Text(next.title).font(.system(size: 16, weight: .medium)).lineLimit(2)
        } else {
          Text("No timer running").font(.system(size: 15, weight: .medium))
        }
      }.padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading)
    }
  }
  private struct UpNext: View {
    let store: Store
    var body: some View {
      VStack(alignment: .leading, spacing: 3) {
        if let item = store.nextItems.first(where: { store.taskToStart($0) != nil }),
          let task = store.taskToStart(item)
        {
          Text(
            item.start > store.now
              ? "Next " + (store.day(0, from: item.start) == store.today ? "at " + KP.time(item.start) : store.sessionLabel(item.start))
              : "Planned for now"
          ).font(.system(size: 12)).foregroundStyle(KP.secondary)
          Text(task.title).font(.system(size: 17, weight: .medium)).lineLimit(2)
            .foregroundStyle(store.color(task).ink)
          Text(KP.duration(task.minutes)).font(.system(size: 12)).foregroundStyle(KP.secondary)
          Spacer(minLength: 0)
          Button(intent: StartTaskIntent(task.id)) {
            Label("Start", systemImage: "play.fill").font(.system(size: 14, weight: .semibold))
              .foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 38)
              .background(KP.focus, in: Capsule())
          }.buttonStyle(.plain)
        } else {
          Text("Nothing planned").font(.system(size: 17, weight: .medium))
          Text("Open KronPal to choose a task.").font(.system(size: 12))
            .foregroundStyle(KP.secondary)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }

  // MARK: Time to leave

  struct LeaveWidget: Widget {
    var body: some WidgetConfiguration {
      StaticConfiguration(kind: "leave", provider: PlanProvider(topic: .leave, step: 60)) { entry in
        LeaveGlance(store: entry.store).onBlack().widgetURL(PlanLink.overview.url)
      }.configurationDisplayName("Time to leave")
        .description("Counts down to when you need to go to the next event.")
        .supportedFamilies([.systemSmall, .accessoryInline])
    }
  }
  private struct LeaveGlance: View {
    @Environment(\.widgetFamily) private var family
    let store: Store
    var body: some View {
      if family == .accessoryInline {
        Text(inline)
      } else if let (event, leave) = store.nextEvent {
        let tone = store.color(event)
        let minutes = max(0, Int((leave.timeIntervalSince(store.now) / 60).rounded(.up)))
        VStack(alignment: .leading, spacing: 2) {
          Image(systemName: "calendar").font(.system(size: 20))
          Spacer(minLength: 0)
          Text(leave < event.start ? "Leave in" : "Starts in").font(.system(size: 13))
          Text(minutes == 0 ? "Now" : KP.duration(minutes)).font(.system(size: 34, weight: .bold))
            .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
          Spacer(minLength: 0)
          Text(event.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
          Text(KP.time(event.start) + "–" + KP.time(event.end)).font(.system(size: 12))
        }.foregroundStyle(tone.ink)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
          .containerBackground(tone.tint, for: .widget)
      } else {
        VStack(alignment: .leading, spacing: 4) {
          Image(systemName: "calendar").font(.system(size: 20))
          Spacer(minLength: 0)
          Text("No more events today").font(.system(size: 16, weight: .medium))
        }.foregroundStyle(KP.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
          .containerBackground(KP.canvas, for: .widget)
      }
    }
    private var inline: String {
      guard let (event, leave) = store.nextEvent else { return "No more events" }
      return event.title + (leave < event.start ? ", leave at " : ", ") + KP.time(leave)
    }
  }

  // MARK: Day load

  struct LoadWidget: Widget {
    var body: some WidgetConfiguration {
      StaticConfiguration(kind: "load", provider: PlanProvider()) { entry in
        LoadGlance(store: entry.store).onBlack().widgetURL(PlanLink.overview.url)
      }.configurationDisplayName("Day load")
        .description("How full today is. The last hours stay open.")
        .supportedFamilies([.systemSmall, .accessoryCircular])
    }
  }
  private struct LoadGlance: View {
    @Environment(\.widgetFamily) private var family
    let store: Store
    var body: some View {
      let load = store.capacity(on: store.today)
      if family == .accessoryCircular {
        Gauge(value: min(1, Double(load.minutes) / Double(max(1, load.limit)))) {
          Image(systemName: "calendar")
        } currentValueLabel: {
          Text("\(load.minutes / 60)h")
        }.gaugeStyle(.accessoryCircular).containerBackground(.clear, for: .widget)
          .accessibilityLabel(KP.duration(load.minutes) + " planned today")
      } else {
        VStack(alignment: .leading, spacing: 2) {
          Text("Today").font(.system(size: 13)).foregroundStyle(KP.secondary)
          Text(KP.duration(load.minutes)).font(.system(size: 28, weight: .bold)).lineLimit(1)
            .minimumScaleFactor(0.7)
          Text("planned").font(.system(size: 13)).foregroundStyle(KP.secondary)
          Spacer(minLength: 0)
          LoadBar(store: store, height: 10)
          Spacer(minLength: 0)
          Text(store.freeLabel(on: store.today)).font(.system(size: 13)).lineLimit(1)
            .minimumScaleFactor(0.8).foregroundStyle(load.over ? KP.warning : KP.focus)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
          .containerBackground(KP.canvas, for: .widget)
      }
    }
  }

  // MARK: Quick add

  struct AddWidget: Widget {
    var body: some WidgetConfiguration {
      StaticConfiguration(kind: "add", provider: PlanProvider()) { _ in AddGlance().onBlack() }
        .configurationDisplayName("Quick add").description("One tap to write something down.")
        .supportedFamilies([.systemSmall, .accessoryCircular]).contentMarginsDisabled()
    }
  }
  private struct AddGlance: View {
    @Environment(\.widgetFamily) private var family
    var body: some View {
      if family == .accessoryCircular {
        Image(systemName: "plus").font(.system(size: 26, weight: .medium))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .widgetURL(PlanLink.newTask.url).accessibilityLabel("New task")
          .containerBackground(for: .widget) { AccessoryWidgetBackground() }
      } else {
        VStack(spacing: 6) {
          link("New task", "plus", KP.focus, KP.focusTint, .newTask)
          link("Note", "pencil", .white, KP.raised, .note)
        }.padding(10).containerBackground(KP.canvas, for: .widget)
      }
    }
    private func link(
      _ title: String, _ icon: String, _ ink: Color, _ fill: Color, _ link: PlanLink
    ) -> some View {
      Link(destination: link.url) {
        HStack(spacing: 12) {
          Image(systemName: icon).frame(width: 20)
          Text(title)
          Spacer(minLength: 0)
        }.font(.system(size: 16, weight: .medium)).foregroundStyle(ink).padding(.horizontal, 14)
          .frame(maxHeight: .infinity).background(fill, in: RoundedRectangle(cornerRadius: 16))
      }
    }
  }

  // MARK: Today

  struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
      StaticConfiguration(kind: "today", provider: PlanProvider(step: 60)) { entry in
        TodayGlance(store: entry.store).onBlack().widgetURL(PlanLink.overview.url)
          .containerBackground(KP.canvas, for: .widget)
      }.configurationDisplayName("Today").description("Your tasks for today, to tick off right here.")
        .supportedFamilies([.systemMedium, .systemLarge]).contentMarginsDisabled()
    }
  }
  private struct TodayGlance: View {
    @Environment(\.widgetFamily) private var family
    let store: Store
    var body: some View {
      let load = KP.duration(store.capacity(on: store.today).minutes)
      if family == .systemMedium {
        HStack(alignment: .top, spacing: 12) {
          VStack(alignment: .leading, spacing: 0) {
            Text(store.today.formatted(.dateTime.weekday(.wide))).font(.system(size: 13))
              .foregroundStyle(KP.focus).lineLimit(1).minimumScaleFactor(0.7)
            Text(store.today.formatted(.dateTime.day())).font(.system(size: 36))
            Spacer(minLength: 0)
            Text(load).font(.system(size: 13, weight: .semibold))
            Text("planned").font(.system(size: 12)).foregroundStyle(KP.secondary)
          }.frame(width: 74, alignment: .leading).padding(.vertical, 6).padding(.leading, 6)
          // Overdue ones have their place in the app and the large widget. There is no room here.
          tasks(store.todayTasks.filter { !store.overdue($0) || $0.id == store.current?.id }, 3) {
            store.current?.id == $0.id ? store.focusCaption : store.project($0.projectID)?.name ?? "Inbox"
          }
        }.padding(10)
      } else {
        VStack(spacing: 10) {
          HStack {
            Text(load + " planned").fontWeight(.semibold)
            Spacer(minLength: 4)
            Text(store.freeLabel(on: store.today)).foregroundStyle(KP.secondary)
          }.font(.system(size: 14)).padding(.horizontal, 6)
          LoadBar(store: store, height: 9).padding(.horizontal, 6)
          tasks(store.todayTasks, 6, line: store.todayLine)
        }.padding(10).padding(.top, 4)
      }
    }
    @ViewBuilder private func tasks(
      _ all: [WorkItem], _ count: Int, line: @escaping (WorkItem) -> String
    ) -> some View {
      if all.isEmpty {
        Text("Nothing open today").font(.system(size: 15)).foregroundStyle(KP.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        VStack(spacing: 5) {
          ForEach(all.prefix(count)) { GlanceRow(store: store, task: $0, line: line($0)) }
          // Rows keep their height when there are few.
          ForEach(min(count, all.count)..<count, id: \.self) { _ in
            Color.clear.accessibilityHidden(true)
          }
        }
      }
    }
  }
  struct GlanceRow: View {
    @Environment(\.widgetRenderingMode) private var mode
    let store: Store
    let task: WorkItem
    let line: String
    var body: some View {
      let tone = store.color(task)
      HStack(spacing: 0) {
        Button(intent: ToggleTaskIntent(task.id, done: store.ticked(task))) {
          Image(systemName: "circle").font(.system(size: 16)).frame(width: 36)
            .frame(maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Complete " + task.title)
        VStack(alignment: .leading, spacing: 0) {
          Text(task.title).font(.system(size: 14)).lineLimit(1)
          Text(line).font(.system(size: 11)).lineLimit(1)
            .foregroundStyle(store.overdue(task) ? Color.fitting(KP.urgent, mode) : Color.fitting(tone.ink, mode))
        }
        Spacer(minLength: 4)
        Text(store.lengthLabel(task)).font(.system(size: 13)).fixedSize()
      }.foregroundStyle(Color.fitting(tone.ink, mode)).padding(.trailing, 12)
        .frame(maxHeight: .infinity).background {
          RoundedRectangle(cornerRadius: 9)
            .fill(mode == .fullColor ? tone.tint : .primary.opacity(0.12))
        }
    }
  }

  // MARK: Week

  struct WeekWidget: Widget {
    var body: some WidgetConfiguration {
      StaticConfiguration(kind: "week", provider: PlanProvider()) { entry in
        WeekGlance(store: entry.store).onBlack().widgetURL(PlanLink.overview.url)
          .containerBackground(KP.canvas, for: .widget)
      }.configurationDisplayName("Week").description("How full each day is. Free days stand out.")
        .supportedFamilies([.systemMedium])
    }
  }
  private struct WeekGlance: View {
    let store: Store
    var body: some View {
      let weekday = store.calendar.component(.weekday, from: store.today)
      let back = (weekday - store.calendar.firstWeekday + 7) % 7
      let days = (0..<7).map { store.day($0 - back) }
      let loads = days.map { store.capacity(on: $0) }
      VStack(spacing: 8) {
        HStack {
          Text("This week").fontWeight(.semibold)
          Spacer()
          Text(KP.duration(loads.reduce(0) { $0 + $1.minutes }) + " planned")
            .foregroundStyle(KP.secondary)
        }.font(.system(size: 13))
        HStack(spacing: 6) {
          ForEach(days.indices, id: \.self) { i in
            VStack(spacing: 4) {
              column(loads[i], isToday: days[i] == store.today)
              Text(days[i].formatted(.dateTime.weekday(.abbreviated)))
                .font(.system(size: 11, weight: days[i] == store.today ? .semibold : .regular))
                .foregroundStyle(days[i] == store.today ? .white : KP.secondary)
            }.accessibilityElement(children: .ignore)
              .accessibilityLabel(
                days[i].formatted(.dateTime.weekday(.wide)) + ", "
                  + KP.duration(loads[i].minutes) + " planned")
          }
        }
      }
    }
    private func column(_ load: Capacity, isToday: Bool) -> some View {
      let total = Double(max(1, store.data.closeMinute - store.data.openMinute))
      return GeometryReader { g in
        RoundedRectangle(cornerRadius: 6).fill(KP.raised).overlay(alignment: .bottom) {
          Rectangle().fill(load.over ? KP.warning : KP.focus).opacity(isToday ? 1 : 0.55)
            .frame(height: g.size.height * min(1, Double(load.minutes) / total))
        }.overlay(alignment: .top) {
          // Above this line the buffer starts.
          KP.secondary.opacity(0.6).frame(height: 1).offset(y: g.size.height * 0.2)
        }.overlay {
          if load.minutes == 0 {
            Text("Free").font(.system(size: 11)).foregroundStyle(KP.secondary)
          }
        }.clipShape(RoundedRectangle(cornerRadius: 6))
      }
    }
  }

  // MARK: Day

  struct DayWidget: Widget {
    var body: some WidgetConfiguration {
      StaticConfiguration(kind: "day", provider: PlanProvider(step: 300)) { entry in
        DayGlance(store: entry.store).onBlack().widgetURL(PlanLink.overview.url)
          .containerBackground(KP.canvas, for: .widget)
      }.configurationDisplayName("Day").description("Today’s calendar with travel and breaks.")
        .supportedFamilies([.systemLarge])
    }
  }
  private struct DayGlance: View {
    private static let hours = 7
    let store: Store
    private func hour(_ date: Date) -> Double {
      date < store.today ? 0 : min(24, date.timeIntervalSince(store.today) / 3600)
    }
    var body: some View {
      let items = store.agenda(on: store.today).filter { !$0.allDay }
      let running = items.filter { $0.start <= store.now && $0.end > store.now }
      let begin = running.map { hour($0.start) }.min() ?? hour(store.now)
      let first = Double(max(0, min(24 - Self.hours, Int(max(begin, hour(store.now) - 2)))))
      let last = first + Double(Self.hours)
      let shown = items.filter { hour($0.end) > first && hour($0.start) < last }
      VStack(spacing: 14) {
        HStack {
          Text(store.today.formatted(.dateTime.weekday(.wide).day())).font(.system(size: 17, weight: .semibold))
          Spacer(minLength: 4)
          Text(store.freeLabel(on: store.today)).font(.system(size: 13))
            .foregroundStyle(KP.secondary)
        }
        GeometryReader { g in
          let step = g.size.height / Double(Self.hours)
          let width = g.size.width - 44
          ZStack(alignment: .topLeading) {
            ForEach(0..<Self.hours, id: \.self) { i in
              HStack(spacing: 0) {
                Text(String(format: "%02d:00", Int(first) + i)).font(.system(size: 11))
                  .foregroundStyle(KP.secondary).frame(width: 44, alignment: .leading)
                KP.line.frame(height: 1)
              }.frame(height: 12).offset(y: step * Double(i) - 6)
            }
            ForEach(Placement.layout(shown.filter { !$0.isBlock })) { place in
              let top = max(0, hour(place.item.start) - first) * step
              let height = max(13, min(Double(Self.hours), hour(place.item.end) - first) * step - top - 1)
              let column = (width + 3) / Double(place.columns)
              item(place.item, height: height).frame(width: column - 3, height: height)
                .offset(x: 44 + column * Double(place.column), y: top)
            }
            HStack(spacing: 0) {
              Circle().fill(KP.now).frame(width: 7, height: 7)
              KP.now.frame(height: 1.5)
            }.padding(.leading, 40).offset(y: (hour(store.now) - first) * step - 3.5)
          }
        }
      }
    }
    @ViewBuilder private func item(_ item: AgendaItem, height: Double) -> some View {
      let tone = store.color(item)
      let quiet: Bool = { if case .event(let e) = item { e.kind != .event } else { false } }()
      let done: Bool = { if case .task(let t) = item { store.ticked(t) } else { false } }()
      let isTask: Bool = { if case .task = item { true } else { false } }()
      HStack(alignment: .top, spacing: 6) {
        if isTask {
          Image(systemName: done ? "checkmark.circle.fill" : "circle").font(.system(size: 10))
            .padding(.top, 2)
        } else if !quiet {
          Capsule().fill(tone.ink).frame(width: 2.5).padding(.vertical, 2)
        }
        VStack(alignment: .leading, spacing: 0) {
          Text(item.label).font(.system(size: 12)).lineLimit(1)
          if height > 32, !quiet {
            Text(KP.time(item.start) + "–" + KP.time(item.end)).font(.system(size: 11))
          }
        }
        Spacer(minLength: 0)
      }.padding(.horizontal, 7).padding(.vertical, height > 22 ? 3 : 0)
        .foregroundStyle(quiet || done ? KP.secondary : tone.ink)
        .frame(maxHeight: .infinity, alignment: height > 32 && !quiet ? .top : .center)
        .background {
          let shape = RoundedRectangle(cornerRadius: 5)
          if quiet {
            shape.fill(KP.canvas).strokeBorder(
              KP.control, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
          } else {
            shape.fill(done ? KP.raised : tone.tint)
          }
        }.clipped()
    }
  }

  // MARK: Project

  struct ProjectEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Project")
    static let defaultQuery = ProjectQuery()
    let id: UUID
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
  }
  struct ProjectQuery: EntityQuery {
    private func all() -> [ProjectEntity] {
      (PlanSnapshot.read()?.projects ?? []).filter { $0.archived == nil }
        .map { ProjectEntity(id: $0.id, name: $0.name) }
    }
    func entities(for ids: [UUID]) async throws -> [ProjectEntity] {
      all().filter { ids.contains($0.id) }
    }
    func suggestedEntities() async throws -> [ProjectEntity] { all() }
    func defaultResult() async -> ProjectEntity? { all().first }
  }
  struct ChooseProjectIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Project"
    @Parameter(title: "Project") var project: ProjectEntity?
  }
  struct ProjectProvider: AppIntentTimelineProvider {
    nonisolated func placeholder(in context: Context) -> PlanEntry {
      MainActor.assumeIsolated { PlanSnapshot.sample.entry(at: .now) }
    }
    func snapshot(for intent: ChooseProjectIntent, in context: Context) async -> PlanEntry {
      let plan = context.isPreview ? .sample : PlanSnapshot.read() ?? PlanSnapshot()
      return plan.entry(at: .now, project: intent.project?.id)
    }
    func timeline(for intent: ChooseProjectIntent, in context: Context) async -> Timeline<PlanEntry> {
      let plan = PlanSnapshot.read() ?? PlanSnapshot()
      return Timeline(
        entries: plan.entries(from: .now, step: nil, project: intent.project?.id), policy: .atEnd)
    }
  }
  struct ProjectWidget: Widget {
    var body: some WidgetConfiguration {
      AppIntentConfiguration(
        kind: "project", intent: ChooseProjectIntent.self, provider: ProjectProvider()
      ) { entry in
        ProjectGlance(store: entry.store, id: entry.project).onBlack().widgetURL(PlanLink.projects.url)
          .containerBackground(KP.canvas, for: .widget)
      }.configurationDisplayName("Project").description("How far a project is, and its next task.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
  }
  private struct ProjectGlance: View {
    @Environment(\.widgetFamily) private var family
    let store: Store
    let id: UUID?
    var body: some View {
      let all = store.activeProjects
      if let project = all.first(where: { $0.id == id }) ?? all.first {
        let summary = store.progress(project)
        let next = store.upcoming.lazy.compactMap { item -> WorkItem? in
          guard case .task(let task) = item, task.projectID == project.id else { return nil }
          return task
        }.first
        VStack(alignment: .leading, spacing: 7) {
          HStack(spacing: 8) {
            Circle().fill(project.color.ink).frame(width: 10, height: 10)
            Text(project.name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
            if let days = store.daysLeft(project) {
              Text(Store.countdown(days)).font(.system(size: 13)).foregroundStyle(KP.secondary)
            }
          }
          line("Tasks done", "\(summary.done) of \(summary.total)")
          let segments = min(30, summary.total)
          SegmentedBar(
            count: segments, value: Double(segments * summary.done) / Double(max(1, summary.total)),
            color: project.color.ink
          ).frame(height: 8)
          if family == .systemLarge {
            line("Time invested", lastDays(project)).padding(.top, 6)
            chart(project)
            if project.deadline != nil {
              Text(store.paceLine(project)).font(.system(size: 13)).lineLimit(2)
            }
            if let next {
              GlanceRow(store: store, task: next, line: next.start.map(store.sessionLabel) ?? "")
                .frame(height: 46).padding(.top, 4)
            }
          } else {
            line("Time invested", summary.investedLine)
            SegmentedBar(count: 1, value: summary.invested / 60 / Double(max(1, summary.estimate)))
              .frame(height: 8)
            Spacer(minLength: 0)
            if let next, let start = next.start {
              Text(
                "Next: " + next.title
                  + (store.day(0, from: start) == store.today
                    ? " at " + KP.time(start) : " · " + store.sessionLabel(start))
              ).font(.system(size: 12)).foregroundStyle(project.color.ink).lineLimit(1)
            }
          }
        }
      } else {
        Text("Add a project in KronPal").foregroundStyle(KP.secondary)
      }
    }
    private func line(_ title: String, _ value: String) -> some View {
      HStack {
        Text(title)
        Spacer(minLength: 4)
        Text(value).foregroundStyle(KP.secondary)
      }.font(.system(size: 13)).lineLimit(1)
    }
    private func seconds(_ project: Project) -> [Double] {
      (-6...0).map { store.projectSeconds(project.id, on: store.day($0)) }
    }
    private func lastDays(_ project: Project) -> String {
      KP.duration(Int(seconds(project).reduce(0, +) / 60)) + " in 7 days"
    }
    private func chart(_ project: Project) -> some View {
      let seconds = seconds(project)
      let peak = max(1, seconds.max() ?? 0)
      return HStack(alignment: .bottom, spacing: 8) {
        ForEach(seconds.indices, id: \.self) { i in
          let minutes = Int(seconds[i] / 60)
          VStack(spacing: 4) {
            GeometryReader { g in
              VStack(spacing: 3) {
                Spacer(minLength: 0)
                if minutes > 0 {
                  Text(String(format: "%d:%02d", minutes / 60, minutes % 60))
                    .font(.system(size: 11)).fixedSize()
                }
                RoundedRectangle(cornerRadius: 4).fill(minutes > 0 ? KP.focus : KP.control)
                  .frame(height: max(2, (g.size.height - 18) * seconds[i] / peak))
              }.frame(maxWidth: .infinity)
            }
            Text(store.day(i - 6).formatted(.dateTime.weekday(.abbreviated)))
              .font(.system(size: 11, weight: i == 6 ? .semibold : .regular))
              .foregroundStyle(i == 6 ? .white : KP.secondary)
          }.accessibilityElement(children: .ignore)
            .accessibilityLabel(store.day(i - 6).formatted(.dateTime.weekday(.wide)))
            .accessibilityValue("\(minutes) minutes")
        }
      }
    }
  }
#endif
