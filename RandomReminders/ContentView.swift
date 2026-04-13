import SwiftUI
import UserNotifications
internal import Combine

// MARK: - Model
// A single reminder entry. Can be saved/loaded as JSON.
struct Reminder: Codable, Identifiable {
    var id: UUID = UUID()
    var message: String
    var days: Set<Int>        // 1 = Mon, 7 = Sun
    var timesPerDay: Int
    var startHour: Int
    var endHour: Int
}

// MARK: - Content View
struct ContentView: View {
    // Persist to disk automatically. Reminders are encoded as JSON Data.
    @AppStorage("reminders") private var remindersData: Data = {
        let defaultReminders = [
            Reminder(message: "A moving man will surely meet his luck",
                     days: [1,2,5,6,7],
                     timesPerDay: 2,
                     startHour: 9,
                     endHour: 21),
            Reminder(message: "Life is finite and unrepeatable",
                     days: [6,7],
                     timesPerDay: 2,
                     startHour: 9,
                     endHour: 21)
        ]
        return (try? JSONEncoder().encode(defaultReminders)) ?? Data()
    }()

    // @State = reactive local variables. When these change, SwiftUI automatically redraws the UI.
    @State private var reminders: [Reminder] = []
    @State private var statusMessage = "Open the app once every 2 weeks to keep reminders running."
    @State private var showingAddSheet = false
    @State private var toastMessage: String = ""
    @State private var showingToast: Bool = false

    var body: some View {
        // nav bar at the top
        NavigationStack {
            // form = ios settings-style grouped layout
            Form {
                // MARK: Reminders Section
                Section(header: Text("Your Reminders")) {
                    // render a row for each reminder
                    ForEach($reminders) { $reminder in
                        NavigationLink(destination: ReminderDetailView(reminder: $reminder, onSave: {
                            saveReminders()
                            scheduleAll()
                        })) {
                            // VStack = vertical layout (like flexbox column). HStack = horizontal (like flexbox row).
                            VStack(alignment: .leading, spacing: 4) {
                                Text(reminder.message)
                                    .font(.body)
                                    .lineLimit(2)
                                HStack(spacing: 6) {
                                    Text(formatDays(reminder.days))
                                    Text("·")
                                    Text("\(reminder.timesPerDay)x/day")
                                    Text("·")
                                    Text("\(formatHour(reminder.startHour))–\(formatHour(reminder.endHour))")
                                }
                                .font(.caption)
                                .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    // swipe-to-delete
                    .onDelete { indices in
                        reminders.remove(atOffsets: indices)
                        saveReminders()
                        scheduleAll()
                    }

                    Button {
                        showingAddSheet = true
                    } label: {
                        Label("Add Reminder", systemImage: "plus")
                    }
                }

                // MARK: Status + Buttons Section
                // footer section: shows status message and buttons
                Section(footer: VStack(alignment: .leading, spacing: 4) {
                    Text(statusMessage)
                        .foregroundColor(.secondary)
                    ReschedulingFooterView(onReschedule: scheduleAll)
                }) {
//                    Button("Schedule All Reminders") {
//                        scheduleAll()
//                        showToast("Reminders scheduled!")
//                    }
//                    .disabled(reminders.isEmpty)
                    
                    // resets 7-day reinstall countdown. click this after rebuilding app from xcode
                    Button("Reset Install Date") {
                        UserDefaults.standard.removeObject(forKey: "installDate")
                        showToast("Install date reset. Reminder: click this after rebuilding app!")
                    }
                    
                    Button("Cancel All Reminders", role: .destructive) {
                        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
                        statusMessage = "All reminders cancelled."
                        showToast("All reminders cancelled.")
                    }

                    // wipes everything from UserDefaults and resets to default reminders
                    Button("Reset All Settings", role: .destructive) {
                        UserDefaults.standard.removeObject(forKey: "reminders")
                        loadReminders()
                        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
                        statusMessage = "Settings reset to defaults."
                        showToast("Settings reset.")
                    }
                    
//                    Button("Test Notification (5 sec)") {
//                                            let content = UNMutableNotificationContent()
//                                            content.title = "Test"
//                                            content.body = "This is a test notification!"
//                                            content.sound = .default
//                                            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
//                                            let request = UNNotificationRequest(identifier: "test", content: content, trigger: trigger)
//                                            UNUserNotificationCenter.current().add(request)
//                                        }
                }
            }
            .navigationTitle("Reminders")
            .toolbar { EditButton() }
            .onAppear { // runs once the screen loads (like ngOnInit)
                loadReminders()
                requestPermission()
                rescheduleIfNeeded()
            }
            .overlay(alignment: .bottom) {  // floats toast on top of everything, anchored to the bottom
                if showingToast {
                    ToastView(message: toastMessage)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.bottom, 32)
                }
            }
            .sheet(isPresented: $showingAddSheet) { // slides up a modal from the bottom. dismissed when user taps cancel or add. 
                AddReminderView { newReminder in
                    reminders.append(newReminder)
                    saveReminders()
                    scheduleAll()
                }
            }
        }
    }

    // MARK: - Persistence
    // encode reminder array to json and store it. appStorage auto writes to disk.
    func saveReminders() {
        remindersData = (try? JSONEncoder().encode(reminders)) ?? Data()
    }
    
    // decode json back into [Reminder] array. fallsback to empty array if fails
    func loadReminders() {
        reminders = (try? JSONDecoder().decode([Reminder].self, from: remindersData)) ?? []
    }

    // MARK: - Permissions
    // request permission from ios to send notifications. only shows the system prompt once ever.
    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async {
                if !granted { statusMessage = "Please enable notifications in Settings." }
            }
        }
    }

    // MARK: - Scheduling
    // on app open, check if notification queue is low. if so, top it up.
    // mechanism that keeps reminders running without manual intervention.
    func rescheduleIfNeeded() {
        UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
            if requests.count < reminders.reduce(0, { $0 + $1.timesPerDay }) {
                DispatchQueue.main.async { scheduleAll() }
            }
        }
    }

    /** CORE SCHEDULING LOGIC */
    // wipes all pending notifications and rebuilds from scratch
    // schedules up to 60 notifications (ios hard cap) across the next 14 days.
    func scheduleAll() {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()

        var scheduled = 0
        let today = Calendar.current.startOfDay(for: Date())

        for dayOffset in 0..<14 {
            guard scheduled < 60 else { break }
            guard let date = Calendar.current.date(byAdding: .day, value: dayOffset, to: today) else { continue }

            // convert ios weekday (1=Sun...7=Sat) to our system (1=Mon...7=Sun)
            let iosWeekday = Calendar.current.component(.weekday, from: date)
            let weekday = iosWeekday == 1 ? 7 : iosWeekday - 1

            for reminder in reminders {
                guard reminder.days.contains(weekday) else { continue }
                guard reminder.startHour < reminder.endHour else { continue }
                let times = randomTimes(count: reminder.timesPerDay,
                                        start: reminder.startHour,
                                        end: reminder.endHour)
                for time in times {
                    guard scheduled < 60 else { break }
                    
                    // build the notification message
                    let content = UNMutableNotificationContent()
                    content.title = "Dustin 👋"
                    content.body = reminder.message
                    content.sound = .default

                    // build exact date/time to fire
                    var components = Calendar.current.dateComponents([.year, .month, .day], from: date)
                    components.hour = time.hour
                    components.minute = time.minute

                    // hand request to ios
                    let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                    let request = UNNotificationRequest(identifier: UUID().uuidString,
                                                        content: content, trigger: trigger)
                    center.add(request)
                    scheduled += 1
                }
            }
        }

        let warning = scheduled >= 60 ? " (iOS 60-notification cap reached)" : ""
        statusMessage = "✅ Scheduled \(scheduled) notifications over 14 days\(warning)"
    }

    // MARK: - Helpers
    // Generates N random hours within the given range, each with a random minute.
    // Uses a Set to avoid scheduling two notifications in the same hour.
    func randomTimes(count: Int, start: Int, end: Int) -> [(hour: Int, minute: Int)] {
        var times: [(Int, Int)] = []
        var usedHours: Set<Int> = []
        let range = start..<end
        let actualCount = min(count, range.count)
        while times.count < actualCount {
            let hour = Int.random(in: range)
            if !usedHours.contains(hour) {
                usedHours.insert(hour)
                times.append((hour, Int.random(in: 0...59)))
            }
        }
        return times
    }

    // Converts a 24h integer to a readable 12h string e.g. 13 → "1PM"
    func formatHour(_ hour: Int) -> String {
        let h = hour % 12 == 0 ? 12 : hour % 12
        let period = hour < 12 ? "AM" : "PM"
        return "\(h)\(period)"
    }

    // Converts a Set of day integers to a readable string e.g. {1,2,3,4,5} → "Mon, Tue, Wed, Thu, Fri"
    func formatDays(_ days: Set<Int>) -> String {
        if days.count == 7 { return "Every day" }
        let names = [1:"Mon",2:"Tue",3:"Wed",4:"Thu",5:"Fri",6:"Sat",7:"Sun"]
        return (1...7).filter { days.contains($0) }.compactMap { names[$0] }.joined(separator: ", ")
    }
    
    // triggers haptic feedback and shows a brief toast message at the bottom of the screen.
    // the toast auto-dismisses after 2 seconds using a delayed async call.
    func showToast(_ message: String) {
            let haptic = UINotificationFeedbackGenerator()
            haptic.notificationOccurred(.success)
            toastMessage = message
            withAnimation { showingToast = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                withAnimation { showingToast = false }
            }
    }
}

// MARK: - Reminder Detail View
// view for an individual reminder
struct ReminderDetailView: View {
    @Environment(\.dismiss) private var dismiss     // injects the system's "go back" function (like a router in angular)
    @Binding var reminder: Reminder                 // a reference to the parent's @state. edits here directly update the original
    var onSave: () -> Void                          // callback passed in from ContentView — called on save to persist and reschedule

    let dayNames = [(1,"Mon"),(2,"Tue"),(3,"Wed"),(4,"Thu"),(5,"Fri"),(6,"Sat"),(7,"Sun")]

    var body: some View {
        Form {
            Section(header: Text("Message")) {
                TextField("Reminder message", text: $reminder.message, axis: .vertical)
                    .lineLimit(3...6)
            }

            Section(header: Text("Days")) {
                // manually construct a two-way binding for each toggle since days is a Set, not a Bool.
                // get: checks if the day is in the Set. set: adds or removes it.
                ForEach(dayNames, id: \.0) { num, name in
                    Toggle(name, isOn: Binding(
                        get: { reminder.days.contains(num) },
                        set: { checked in
                            if checked { reminder.days.insert(num) }
                            else { reminder.days.remove(num) }
                        }
                    ))
                }
            }

            Section(header: Text("Frequency")) {
                Stepper("Times per day: \(reminder.timesPerDay)",
                        value: $reminder.timesPerDay, in: 1...10)
            }

            Section(header: Text("Time Window")) {
                Picker("Start time", selection: $reminder.startHour) {
                    ForEach(0..<24, id: \.self) { Text(formatHour($0)).tag($0) }
                }

                Picker("End time", selection: $reminder.endHour) {
                    ForEach(0..<24, id: \.self) { Text(formatHour($0)).tag($0) }
                }
            }
        }
        .navigationTitle("Edit Reminder")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                // save persists + reschedules, then dismisses back to the main screen
                Button("Save") {
                    onSave()
                    dismiss()
                }
                .disabled(reminder.message.trimmingCharacters(in: .whitespaces).isEmpty || reminder.days.isEmpty || reminder.startHour >= reminder.endHour)
            }
        }
    }

    func formatHour(_ hour: Int) -> String {
        let h = hour % 12 == 0 ? 12 : hour % 12
        let period = hour < 12 ? "AM" : "PM"
        return "\(h):00 \(period)"
    }
}

// MARK: - Add Reminder View
// view for adding a reminder
// presented as a modal sheet. holds its own local @state since nothing exists yet to bind to.
struct AddReminderView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var days: Set<Int> = [1,2,3,4,5]
    @State private var timesPerDay = 3
    @State private var startHour = 9
    @State private var endHour = 21

    var onAdd: (Reminder) -> Void
    let dayNames = [(1,"Mon"),(2,"Tue"),(3,"Wed"),(4,"Thu"),(5,"Fri"),(6,"Sat"),(7,"Sun")]

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("Message")) {
                    TextField("Reminder message", text: $message, axis: .vertical)
                        .lineLimit(3...6)
                }

                Section(header: Text("Days")) {
                    ForEach(dayNames, id: \.0) { num, name in
                        Toggle(name, isOn: Binding(
                            get: { days.contains(num) },
                            set: { checked in
                                if checked { days.insert(num) }
                                else { days.remove(num) }
                            }
                        ))
                    }
                }

                Section(header: Text("Frequency")) {
                    Stepper("Times per day: \(timesPerDay)", value: $timesPerDay, in: 1...10)
                }

                Section(header: Text("Time Window")) {
                    Picker("Start time", selection: $startHour) {
                        ForEach(0..<24, id: \.self) { Text(formatHour($0)).tag($0) }
                    }
                    Picker("End time", selection: $endHour) {
                        ForEach(0..<24, id: \.self) { Text(formatHour($0)).tag($0) }
                    }
                }
            }
            .navigationTitle("New Reminder")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let r = Reminder(message: message, days: days,
                                         timesPerDay: timesPerDay,
                                         startHour: startHour, endHour: endHour)
                        onAdd(r)
                        dismiss()
                    }
                    .disabled(message.trimmingCharacters(in: .whitespaces).isEmpty || days.isEmpty || startHour >= endHour)
                }
            }
        }
    }

    func formatHour(_ hour: Int) -> String {
        let h = hour % 12 == 0 ? 12 : hour % 12
        let period = hour < 12 ? "AM" : "PM"
        return "\(h):00 \(period)"
    }
}

// MARK: - Rescheduling Footer
// shows a countdown to when the app needs to be reinstalled from Xcode (free apple ID expires every 7 days).
struct ReschedulingFooterView: View {
    var onReschedule: () -> Void
    @AppStorage("installDate") private var installDateStorage: Double = Date().timeIntervalSince1970    // installDate is saved to disk so the countdown survives app restarts
    @State private var daysRemaining: Int = 0
    let timer = Timer.publish(every: 3600, on: .main, in: .common).autoconnect()        // timer fires every hr to refresh the countdown

    var expiryDate: Date {
        let installDate = Date(timeIntervalSince1970: installDateStorage)
        return Calendar.current.date(byAdding: .day, value: 7, to: installDate) ?? Date()
    }

    var body: some View {
        Text("Plug into Xcode every 7 days to reinstall (free Apple ID requirement). \(daysRemaining) day\(daysRemaining == 1 ? "" : "s") remaining.")
            .foregroundColor(.secondary)
            .onReceive(timer) { _ in update() }
            .onAppear { update() }
    }

    func update() {
        let diff = Calendar.current.dateComponents([.day], from: Date(), to: expiryDate).day ?? 0
        daysRemaining = max(diff, 0)
        if daysRemaining == 0 { onReschedule() }
    }
}

// MARK: - Toast View
struct ToastView: View {
    let message: String

    var body: some View {
        Text(message)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial) // blurred background
            .cornerRadius(20)
            .shadow(radius: 4)
    }
}

#Preview {
    ContentView()
}

/**
Data flow

     User adds / edits / deletes a reminder
             ↓
     @State updates → SwiftUI redraws the list automatically
             ↓
     saveReminders() → encodes array to JSON → stored in @AppStorage
             ↓
     scheduleAll() → loops over next 14 days
                   → picks random times per reminder per day
                   → builds up to 60 notification requests
             ↓
     UNUserNotificationCenter → iOS holds all scheduled requests
             ↓
     App closes
             ↓
     iOS fires notifications on schedule, even when app is closed
             ↓
     User opens app again
             ↓
     rescheduleIfNeeded() → if queue is running low → calls scheduleAll() again
             ↓
     ↻ repeats every ~14 days
 */
