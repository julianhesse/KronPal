#if os(macOS)
  import SwiftUI

  struct PipView: View {
    @Environment(Store.self) private var store
    let pip: FocusPip
    @State private var draft = ""
    @FocusState private var typing: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showsControls: Bool { pip.hovering && store.current != nil }
    private var isEmpty: Bool {
      store.current == nil && store.lastCompleted == nil && store.alarm == nil
    }

    var body: some View {
      let shape = RoundedRectangle(cornerRadius: pip.small ? 20 : 22)
      Group {
        if pip.small { compact } else if store.alarm != nil { alarm } else { full }
      }
      .frame(width: pip.size.width, height: pip.size.height)
      .background(KP.surface, in: shape)
      .overlay { shape.strokeBorder(KP.control).allowsHitTesting(false) }
      .overlay { if store.alarm != nil { AlarmOutline(color: store.alarmColor, radius: 22) } }
      .contentShape(shape)
      .gesture(WindowDragGesture())
      .foregroundStyle(.white).buttonStyle(.plain)
      .contextMenu { menu }
      .accessibilityElement(children: .contain)
      .accessibilityActions { menu }
      .onChange(of: store.steps != nil) { _, value in pip.setHasSteps(value) }
      .onChange(of: store.alarm != nil) { _, value in pip.setAlarming(value) }
      .onChange(of: isEmpty) { _, empty in
        if empty { pip.close() }
      }
    }

    // MARK: Full size

    private var full: some View {
      VStack(spacing: 0) {
        HStack(spacing: 16) {
          if let task = store.current {
            dial(84, line: 8, button: 48, icon: 18)
            VStack(alignment: .leading, spacing: 0) {
              Text(task.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                .foregroundStyle(store.color(task).ink).help(task.title)
                .padding(.trailing, pip.hovering ? 70 : 0)
              Text(store.timerText).font(.system(size: 42, weight: .bold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6).frame(height: 44)
              Text(store.focusCaption)
                .font(.system(size: 13, weight: store.running ? .regular : .semibold))
                .foregroundStyle(store.running ? KP.secondary : KP.warning)
            }
          } else {
            finishedMark(84, icon: 34)
            VStack(alignment: .leading, spacing: 3) {
              Text("Completed").font(.system(size: 24, weight: .semibold))
              Text(store.lastCompleted?.title ?? "").font(.system(size: 14)).lineLimit(1)
                .foregroundStyle(KP.secondary)
            }
          }
          Spacer(minLength: 0)
        }.frame(height: 84).padding(.horizontal, 4)
        if pip.hasSteps {
          stepRow.frame(height: 38).padding(.top, 16)
        }
        row.frame(height: 38).padding(.top, pip.hasSteps ? 8 : 16)
      }
      .padding(12)
      .overlay(alignment: .topTrailing) {
        if pip.hovering {
          HStack(spacing: 4) {
            if store.current != nil {
              corner("plus", "Add a subtask") { pip.startWriting(step: true) }
            }
            corner("arrow.up.right", "Open KronPal") { pip.returnToApp(store) }
            corner("xmark", "Close") { pip.dismiss(store) }
          }.padding(10)
        }
      }
    }

    // MARK: Alarm

    private var alarm: some View {
      VStack(spacing: 16) {
        HStack(spacing: 16) {
          AlarmBell(color: store.alarmColor, side: 72)
          VStack(alignment: .leading, spacing: 2) {
            Text(store.alarmTitle).font(.system(size: 22, weight: .bold))
              .foregroundStyle(store.alarmColor).lineLimit(1)
            Text(store.alarmName ?? "").font(.system(size: 14, weight: .medium)).lineLimit(2)
              .help(store.alarmName ?? "")
            Text(store.alarmDetail).font(.system(size: 12)).foregroundStyle(KP.secondary)
          }
          Spacer(minLength: 0)
        }.frame(height: 84).padding(.horizontal, 4)
        HStack(spacing: 8) {
          if store.alarm?.isStart == true {
            key("Start", icon: "play.fill", fill: KP.focus, ink: .black, label: "Start") {
              // There is no room here to pick a task for a time block.
              if let task = store.task(store.alarm?.taskID) {
                store.start(task)
              } else {
                store.startAlarm()
                pip.returnToApp(store)
              }
            }
          } else {
            key("+5m", width: 58, label: "Add 5 minutes") { store.extendFocus(5) }
            key(
              "Done", icon: "checkmark", fill: KP.focus, ink: .black, label: "Complete task"
            ) { store.complete() }
          }
          key("Snooze", width: 78, label: "Remind me again in \(Store.snoozeMinutes) minutes") {
            store.snoozeAlarm()
          }
          key("", icon: "xmark", width: 38, label: "Dismiss alarm") { store.dismissAlarm() }
        }.frame(height: 38)
      }.padding(12)
    }

    /// The subtask to work on now. Ticking it off brings up the next one.
    @ViewBuilder private var stepRow: some View {
      if let task = store.current, let steps = store.steps {
        let hue = store.color(task)
        HStack(spacing: 8) {
          Button {
            store.completeStep()
          } label: {
            Image(systemName: steps.next == nil ? "checkmark.circle.fill" : "circle")
              .font(.system(size: 16)).burst(hue.ink, on: steps.done)
              .frame(width: 22, height: 30).contentShape(Rectangle())
          }.disabled(steps.next == nil).help("Complete subtask")
            .accessibilityLabel(steps.next.map { "Complete " + $0.title } ?? "All subtasks done")
          Menu {
            stepList(steps)
          } label: {
            HStack(spacing: 8) {
              ZStack(alignment: .leading) {
                Text(steps.next?.title ?? "All subtasks done").fontWeight(.medium).lineLimit(1)
                  .id(steps.next?.id)
                  .transition(reduceMotion ? .opacity : .push(from: .bottom))
              }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).clipped()
                .animation(.easeOut(duration: 0.2), value: steps.next?.id)
              Text("\(steps.done) of \(steps.total)").monospacedDigit().fixedSize()
                .contentTransition(.numericText(value: Double(steps.done)))
                .animation(KP.motion(.snappy), value: steps.done)
              Image(systemName: "chevron.up.chevron.down").font(
                .system(size: 10, weight: .semibold))
            }.contentShape(Rectangle())
          }.menuStyle(.button).menuIndicator(.hidden)
            .help((steps.next.map { $0.title + "\n" } ?? "") + "Click to choose a subtask")
            .accessibilityLabel(
              "Subtask: \(steps.next?.title ?? "all done"), \(steps.done) of \(steps.total) done")
        }.font(.system(size: 13)).foregroundStyle(hue.ink).padding(.leading, 5)
          .padding(.trailing, 12).frame(maxHeight: .infinity)
          .background(hue.tint, in: RoundedRectangle(cornerRadius: 10))
      }
    }

    /// All subtasks. Open ones can be picked, the checkmark is on the one shown now.
    @ViewBuilder private func stepList(_ steps: StepProgress) -> some View {
      let open = steps.rows.filter { !$0.done }
      let done = steps.rows.filter(\.done)
      ForEach(open) { row in
        Toggle(
          String(repeating: "    ", count: row.depth) + row.item.title,
          isOn: Binding(
            get: { row.id == steps.next?.id }, set: { _ in store.pickStep(row.item) }))
      }
      if !done.isEmpty {
        Section("Done") {
          ForEach(done) { row in Button(row.item.title) {}.disabled(true) }
        }
      }
      Divider()
      Button("Add Subtask…") { pip.startWriting(step: true) }
    }

    @ViewBuilder private var row: some View {
      if pip.writing {
        noteField
      } else if store.awaySince != nil {
        awayRow
      } else if showsControls {
        let task = store.nextTask
        HStack(spacing: 8) {
          key("-5m", width: 58, label: "Remove 5 minutes") { store.adjust(-5) }
          key("+5m", width: 58, label: "Add 5 minutes") { store.adjust(5) }
          key(
            task == nil ? "Note" : "", icon: "pencil",
            width: task == nil ? 84 : 38, label: "Write a note"
          ) { pip.startWriting() }
          startNextKey(task)
          doneKey
        }
      } else {
        let leaving = store.eventSoon
        let item = store.nextItems(limit: 1, leaving: leaving).first
        if store.pipRow(leaving: leaving != nil) == .overtime {
          HStack(spacing: 8) {
            key("+5m", label: "Add 5 minutes") { store.adjust(5) }
            startNextKey(store.taskToStart(item))
            doneKey
          }
        } else {
          nextRow(item, leaving: leaving != nil)
        }
      }
    }

    private func nextRow(_ item: AgendaItem?, leaving: Bool) -> some View {
      let alert = leaving ? item.map { store.color($0) } : nil
      let soon = alert != nil
      return HStack(spacing: 8) {
        if let next = item {
          let title = store.nextTitle(next)
          Circle().fill(store.color(next).ink).frame(width: 8, height: 8)
          if !soon { Text("Next").foregroundStyle(KP.secondary) }
          Text(title).fontWeight(.medium).lineLimit(1).help(title)
          Spacer(minLength: 4)
          if store.current == nil, let task = store.taskToStart(next) {
            Button {
              store.start(task)
            } label: {
              Text("Start").fontWeight(.semibold).foregroundStyle(.black)
                .frame(width: 60, height: 28).background(KP.focus, in: Capsule())
            }.accessibilityLabel("Start " + task.title).padding(.trailing, -6)
          } else {
            Text(store.pipDetail(next, leaving: soon)).fontWeight(soon ? .semibold : .regular)
              .foregroundStyle(alert?.ink ?? KP.secondary).fixedSize()
          }
        } else {
          Text("Nothing else scheduled").foregroundStyle(KP.secondary)
          Spacer(minLength: 0)
        }
      }.font(.system(size: 13)).padding(.horizontal, 12).frame(maxHeight: .infinity)
        .foregroundStyle(alert?.ink ?? .white)
        .background(alert?.tint ?? KP.raised, in: RoundedRectangle(cornerRadius: 10))
    }

    private var awayRow: some View {
      HStack(spacing: 8) {
        Text("Still working since " + KP.time(store.awaySince ?? store.minute) + "?")
          .font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
          .help(store.awayMessage)
        Spacer(minLength: 0)
        key("Yes", width: 50, label: "Yes, count the time") { store.resolveAway(worked: true) }
        key("No", width: 50, label: "No, leave it out") { store.resolveAway(worked: false) }
      }.padding(.leading, 4)
    }

    private var noteField: some View {
      HStack(spacing: 8) {
        Image(systemName: pip.writesStep ? "plus" : "pencil").foregroundStyle(KP.secondary)
        TextField(
          pip.writesStep ? "Add subtask" : "Quick note", text: $draft,
          prompt: Text(pip.writesStep ? "Add a subtask" : "Write down a thought")
            .foregroundStyle(KP.secondary)
        ).textFieldStyle(.plain).focused($typing)
          .onSubmit {
            let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            if pip.writesStep, let task = store.current, !text.isEmpty {
              store.addStep(text, to: task)
              draft = ""
              typing = true  // Ready for the next one. Return without text ends it.
              return
            }
            if !text.isEmpty, !pip.writesStep { store.addNote(text) }
            endNote()
          }
          .onExitCommand { endNote() }
        Text(pip.writesStep && draft.isEmpty ? "Return to finish" : "Return to save").font(
          .system(size: 12)
        ).foregroundStyle(KP.secondary).fixedSize()
      }.font(.system(size: 13)).padding(.horizontal, 12).frame(maxHeight: .infinity)
        .background(KP.canvas, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(KP.focus, lineWidth: 1.5) }
        .onAppear { typing = true }
    }

    private func endNote() {
      draft = ""
      pip.stopWriting()
    }

    // MARK: Smallest size

    private var compact: some View {
      HStack(spacing: 11) {
        if store.current != nil {
          dial(45, line: 5, button: 26, icon: 11)
          Text(store.timerText).font(.system(size: 27, weight: .bold)).monospacedDigit()
            .foregroundStyle(store.running ? .white : KP.warning)
            .lineLimit(1).minimumScaleFactor(0.6)
        } else {
          finishedMark(45, icon: 19)
          Text("Done").font(.system(size: 20, weight: .semibold))
        }
        Spacer(minLength: 0)
      }.padding(.horizontal, 11)
    }

    // MARK: Pieces

    private func dial(_ side: CGFloat, line: CGFloat, button: CGFloat, icon: CGFloat) -> some View {
      ZStack {
        Circle().strokeBorder(KP.control, lineWidth: line)
        Circle().inset(by: line / 2).trim(from: 0, to: store.fraction)
          .stroke(store.running ? KP.focus : KP.warning, lineWidth: line)
          .rotationEffect(.degrees(-90))
          .animation(KP.motion(.smooth(duration: 0.5)), value: store.planned)
        Button {
          store.toggleTimer()
        } label: {
          Image(systemName: store.running ? "pause.fill" : "play.fill").font(.system(size: icon))
            .contentTransition(.symbolEffect(.replace))
            .animation(KP.motion(.snappy(duration: 0.25)), value: store.running)
            .foregroundStyle(.black).frame(width: button, height: button)
            .background(KP.focus, in: Circle()).contentShape(Circle())
        }.buttonStyle(PressStyle()).help(store.running ? "Pause" : "Resume")
          .accessibilityLabel(store.running ? "Pause" : "Resume")
      }.frame(width: side, height: side)
    }

    private func finishedMark(_ side: CGFloat, icon: CGFloat) -> some View {
      Image(systemName: "checkmark").font(.system(size: icon, weight: .semibold))
        .foregroundStyle(.black).frame(width: side, height: side)
        .background(KP.focus, in: Circle()).popIn(KP.focus).accessibilityHidden(true)
    }

    /// Leaves the current task open and moves on to the next one in the plan.
    @ViewBuilder private func startNextKey(_ task: WorkItem?) -> some View {
      if let task {
        key("", icon: "forward.end.fill", width: 38, label: "Start next: " + task.title) {
          store.start(task)
        }
      }
    }

    private var doneKey: some View {
      key(
        "Done", icon: "checkmark", fill: KP.focusTint, ink: KP.focus,
        label: store.steps?.next == nil ? "Complete task" : "Complete subtask"
      ) { store.completeStep() }
    }

    private func key(
      _ title: String, icon: String? = nil, width: CGFloat? = nil, fill: Color = KP.raised,
      ink: Color = .white, label: String, action: @escaping () -> Void
    ) -> some View {
      Button(action: action) {
        HStack(spacing: 6) {
          if let icon { Image(systemName: icon) }
          if !title.isEmpty { Text(title) }
        }.font(.system(size: 13, weight: .semibold)).foregroundStyle(ink)
          .frame(width: width).frame(maxWidth: width == nil ? .infinity : nil, maxHeight: .infinity)
          .background(fill, in: RoundedRectangle(cornerRadius: 10))
          .contentShape(RoundedRectangle(cornerRadius: 10))
      }.buttonStyle(PressStyle()).help(label).accessibilityLabel(label)
    }

    private func corner(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View
    {
      Button(action: action) {
        Image(systemName: icon).font(.system(size: 11, weight: .bold)).frame(width: 26, height: 26)
          .background(KP.control, in: Circle()).contentShape(Circle())
      }.help(label).accessibilityLabel(label)
    }


    /// Everything hovering offers, for right-click and VoiceOver.
    @ViewBuilder private var menu: some View {
      if store.current != nil {
        Button(store.running ? "Pause" : "Resume") { store.toggleTimer() }
        Button("Add 5 Minutes") { store.adjust(5) }
        Button("Remove 5 Minutes") { store.adjust(-5) }
        if let step = store.steps?.next {
          Button("Complete “\(step.title)”") { store.completeStep() }
        }
        Button("Complete Whole Task") { store.complete() }
        if let next = store.nextTask {
          Button("Start Next: “\(next.title)”") { store.start(next) }
        }
        Button("Choose Another Task…") {
          store.chooseFocus()
          pip.returnToApp(store)
        }
        Button("Add a Subtask") { pip.startWriting(step: true) }
        Divider()
      } else if let task = store.nextTask {
        Button("Start “\(task.title)”") { store.start(task) }
        Divider()
      }
      Button("Write a Note") { pip.startWriting() }
      Button(pip.small ? "Make Larger" : "Make Smaller") { pip.setSmall(!pip.small) }
        .disabled(pip.writing)
      Divider()
      Button("Open KronPal") { pip.returnToApp(store) }
      Button("Close") { pip.dismiss(store) }
    }
  }
#endif
