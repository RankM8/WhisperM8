import Foundation

/// Zeitraum der Statistik-Seite. `yesterday` ist der ganze Vortag, `lastWeek` und `lastMonth` sind die ganze
/// Vorwoche bzw. der ganze Vormonat; `custom` nimmt die Tage aus
/// `StatisticsDayRange`.
enum StatisticsPeriod: String, CaseIterable, Identifiable, Sendable {
    case day
    case yesterday
    case week
    case lastWeek
    case month
    case lastMonth
    case all
    case custom

    var id: String { rawValue }
}

/// Frei gewählter Zeitraum: ganze Tage von `from` bis einschließlich `to`.
/// Vertauschte Grenzen werden getauscht.
struct StatisticsDayRange: Equatable, Sendable {
    var from: Date
    var to: Date

    /// Ab dieser Länge zeigt das Diagramm Monate statt Tage.
    static let maximumDailyBuckets = 62

    /// Standard, solange nichts gewählt ist: die letzten 30 Tage bis heute.
    static func lastThirtyDays(now: Date, calendar: Calendar) -> StatisticsDayRange {
        let today = calendar.startOfDay(for: now)
        return StatisticsDayRange(from: calendar.date(byAdding: .day, value: -29, to: today) ?? today, to: today)
    }

    /// Beginn des ersten und Ende (exklusiv, Mitternacht) des letzten Tags.
    func interval(calendar: Calendar) -> (start: Date, end: Date) {
        let lower = calendar.startOfDay(for: min(from, to))
        let upper = calendar.startOfDay(for: max(from, to))
        return (lower, calendar.date(byAdding: .day, value: 1, to: upper) ?? upper)
    }
}

/// Fertig gerechnete Werte für die Statistik-Seite. Rein und ohne I/O: aus
/// `StatsDatabase` + Zeitraum + Einstellungen. Die Seite rechnet nichts selbst.
struct StatisticsReport: Equatable, Sendable {
    /// Ein Balken im Zeit-Diagramm (Stunde, Tag oder Monat).
    struct Bucket: Equatable, Sendable, Identifiable {
        var id: Int
        /// Achsenbeschriftung, leer = keine Beschriftung an diesem Balken.
        var label: String
        /// Ausführlich für den Tooltip („Montag, 2. Nov.“).
        var detail: String
        var activeSeconds: Double
        var agentSeconds: Double
        /// Liegt in der Zukunft: „noch keine Daten“ statt 0.
        var isFuture: Bool
    }

    struct ModelRow: Equatable, Sendable, Identifiable {
        var id: String { model }
        var model: String
        var displayName: String
        var isOpenAI: Bool
        var usage: TokenUsage
        /// `nil`: Modell ohne bekannten Preis.
        var usd: Double?
        var eur: Double?
        /// Anzeigename des Modells, dessen Preis geschätzt angesetzt ist;
        /// `nil` bei Listenpreis oder ohne Preis.
        var estimatedFrom: String?
    }

    struct ProjectRow: Equatable, Sendable, Identifiable {
        var id: String { name }
        var name: String
        var eur: Double
        var tokens: Int
        var chats: Int
    }

    struct LimitRow: Equatable, Sendable, Identifiable {
        var id: String { account }
        var account: String
        var provider: String
        var plan: String?
        var current: LimitSnapshot?
        /// Älteste zuerst, genau 8 Einträge (`nil` = keine Daten für die Woche).
        var weeklyPeaks: [Double?]
        var weeksAtLimit: Int
    }

    struct GitRow: Equatable, Sendable, Identifiable {
        var id: String { project }
        var project: String
        var commits: Int
        var pullRequests: Int
    }

    var period: StatisticsPeriod
    var rangeStart: Date
    var rangeEnd: Date
    /// Tage im Zeitraum bis heute (für Abo-Anteil und Durchschnitte).
    var elapsedDays: Int
    /// Tage mit aktiver Zeit > 0.
    var activeDays: Int

    // Zeit
    var activeSeconds: Double
    var foregroundSeconds: Double
    var agentSeconds: Double
    /// Summe über alle Chats: Arbeiten drei Chats eine Stunde gleichzeitig, sind das drei Stunden.
    var agentTotalSeconds: Double
    var averageConcurrent: Double
    var peakConcurrent: Int
    var previousActiveSeconds: Double?
    var buckets: [Bucket]

    // Token & Geld
    var accounts: [String]
    var models: [ModelRow]
    var totalUSD: Double
    var totalEUR: Double
    var usdEurRate: Double
    var projects: [ProjectRow]
    var subscriptionMonthlyEUR: Double
    var subscriptionCostEUR: Double
    /// Gegenwert ÷ Abo-Kosten im Zeitraum. `nil` ohne Abos.
    var leverage: Double?

    // Chats
    var chatsStarted: Int
    var chatsByKind: [StatsChatKind: Int]
    var subagents: Int

    // Diktate
    var dictations: Int
    var dictationAudioSeconds: Double
    var dictationWords: Int
    /// Häufigste Modi, absteigend.
    var dictationModes: [(name: String, count: Int)]

    // Git
    var commits: Int
    var pullRequests: Int
    var git: [GitRow]

    // Limits (unabhängig vom Zeitraum)
    var limits: [LimitRow]

    var totalTokens: Int { models.reduce(0) { $0 + $1.usage.totalTokens } }
    /// Token von Modellen ohne bekannten Preis; sie fehlen im Gegenwert.
    var unpricedTokens: Int { models.filter { $0.usd == nil }.reduce(0) { $0 + $1.usage.totalTokens } }

    static func == (lhs: StatisticsReport, rhs: StatisticsReport) -> Bool {
        lhs.period == rhs.period && lhs.rangeStart == rhs.rangeStart && lhs.rangeEnd == rhs.rangeEnd
            && lhs.activeSeconds == rhs.activeSeconds && lhs.agentSeconds == rhs.agentSeconds
            && lhs.agentTotalSeconds == rhs.agentTotalSeconds
            && lhs.buckets == rhs.buckets && lhs.models == rhs.models && lhs.projects == rhs.projects
            && lhs.chatsStarted == rhs.chatsStarted && lhs.dictations == rhs.dictations
            && lhs.limits == rhs.limits && lhs.git == rhs.git && lhs.leverage == rhs.leverage
            && lhs.dictationModes.map(\.name) == rhs.dictationModes.map(\.name)
            && lhs.dictationModes.map(\.count) == rhs.dictationModes.map(\.count)
    }
}

extension StatisticsReport {
    /// Rechnet den Bericht. `accountFilter`: nur dieses Konto (`nil` = alle).
    static func build(
        database: StatsDatabase,
        period: StatisticsPeriod,
        customRange: StatisticsDayRange? = nil,
        accountFilter: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current,
        subscriptions: [StatisticsSubscription] = [],
        usdEurRate: Double = StatisticsSettings.fallbackUsdEurRate,
        locale: Locale = .current
    ) -> StatisticsReport {
        let range = dateRange(for: period, customRange: customRange, database: database, now: now, calendar: calendar)
        // `range.end` ist exklusiv (Mitternacht danach): sonst zählte bei
        // vergangenen Zeiträumen der erste Tag danach mit.
        let lastMoment = min(range.end.addingTimeInterval(-1), now)
        let dayKeys = range.start <= lastMoment ? keys(from: range.start, through: lastMoment, calendar: calendar) : []
        let days = dayKeys.compactMap { database.days[$0] }

        // Zeit
        let active = days.reduce(0) { $0 + $1.activeSeconds }
        let foreground = days.reduce(0) { $0 + $1.foregroundSeconds }
        let agent = days.reduce(0) { $0 + $1.agentWorkingSeconds }
        let concurrency = days.reduce(0) { $0 + $1.concurrencySeconds }
        let peak = days.map(\.peakConcurrent).max() ?? 0
        let elapsedDays = max(1, dayKeys.count)
        let activeDays = days.filter { $0.activeSeconds > 0 }.count

        var previousActive: Double?
        if let prev = previousRange(for: period, range: range, calendar: calendar) {
            let prevKeys = keys(from: prev.start, through: prev.end, calendar: calendar)
            let value = prevKeys.compactMap { database.days[$0]?.activeSeconds }.reduce(0, +)
            previousActive = prevKeys.contains { database.days[$0] != nil } ? value : nil
        }

        // Token
        var perModel: [String: TokenUsage] = [:]
        var accountSet = Set<String>()
        var perProject: [String: (eur: Double, tokens: Int)] = [:]
        var chatsPerProject: [String: Int] = [:]
        for day in days {
            for (model, accounts) in day.tokens {
                for (account, usage) in accounts {
                    accountSet.insert(account)
                    if let accountFilter, account != accountFilter { continue }
                    perModel[model, default: TokenUsage()].add(usage)
                }
            }
            if accountFilter == nil {
                for (project, models) in day.projectTokens {
                    for (model, usage) in models {
                        let eur = (ModelPricing.costUSD(model: model, usage: usage) ?? 0) * usdEurRate
                        perProject[project, default: (0, 0)].eur += eur
                        perProject[project, default: (0, 0)].tokens += usage.totalTokens
                    }
                }
            }
            for (project, count) in day.projectChats {
                chatsPerProject[project, default: 0] += count
            }
        }
        let models = perModel.map { model, usage -> ModelRow in
            let usd = ModelPricing.costUSD(model: model, usage: usage)
            return ModelRow(
                model: model,
                displayName: ModelPricing.displayName(for: model),
                isOpenAI: ModelPricing.isOpenAIModel(model),
                usage: usage,
                usd: usd,
                eur: usd.map { $0 * usdEurRate },
                estimatedFrom: ModelPricing.estimate(for: model).map { ModelPricing.displayName(for: $0.basis) }
            )
        }
        .filter { !$0.usage.isEmpty }
        .sorted { ($0.usd ?? -1, $0.usage.totalTokens) > ($1.usd ?? -1, $1.usage.totalTokens) }
        let totalUSD = models.compactMap(\.usd).reduce(0, +)
        let totalEUR = totalUSD * usdEurRate

        let projectNames = Set(perProject.keys).union(chatsPerProject.keys)
        let projects = projectNames.map { name in
            ProjectRow(
                name: name,
                eur: perProject[name]?.eur ?? 0,
                tokens: perProject[name]?.tokens ?? 0,
                chats: chatsPerProject[name] ?? 0
            )
        }
        .sorted { ($0.eur, $0.chats) > ($1.eur, $1.chats) }

        // Geld
        let monthly = subscriptions.reduce(0) { $0 + $1.monthlyTotal }
        let subscriptionCost = monthly * 12 / 365 * Double(elapsedDays)
        let leverage = subscriptionCost > 0 ? totalEUR / subscriptionCost : nil

        // Chats
        var byKind: [StatsChatKind: Int] = [:]
        for day in days {
            for (raw, count) in day.chatsStarted {
                guard let kind = StatsChatKind(rawValue: raw) else { continue }
                byKind[kind, default: 0] += count
            }
        }

        // Diktate
        var modes: [String: Int] = [:]
        for day in days { for (mode, count) in day.dictationModes { modes[mode, default: 0] += count } }

        // Git
        var commitsByProject: [String: Int] = [:]
        var prsByProject: [String: Int] = [:]
        for day in days {
            for (p, c) in day.commits { commitsByProject[p, default: 0] += c }
            for (p, c) in day.pullRequests { prsByProject[p, default: 0] += c }
        }
        let git = Set(commitsByProject.keys).union(prsByProject.keys).map {
            GitRow(project: $0, commits: commitsByProject[$0] ?? 0, pullRequests: prsByProject[$0] ?? 0)
        }
        .sorted { ($0.commits + $0.pullRequests, $1.project) > ($1.commits + $1.pullRequests, $0.project) }

        return StatisticsReport(
            period: period,
            rangeStart: range.start,
            rangeEnd: range.end,
            elapsedDays: elapsedDays,
            activeDays: activeDays,
            activeSeconds: active,
            foregroundSeconds: foreground,
            agentSeconds: agent,
            agentTotalSeconds: concurrency,
            averageConcurrent: agent > 0 ? concurrency / agent : 0,
            peakConcurrent: peak,
            previousActiveSeconds: previousActive,
            buckets: buckets(for: period, database: database, range: range, now: now, calendar: calendar, locale: locale),
            accounts: accountSet.sorted { lhs, rhs in
                if lhs == "main" { return true }
                if rhs == "main" { return false }
                return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
            },
            models: models,
            totalUSD: totalUSD,
            totalEUR: totalEUR,
            usdEurRate: usdEurRate,
            projects: projects,
            subscriptionMonthlyEUR: monthly,
            subscriptionCostEUR: subscriptionCost,
            leverage: leverage,
            chatsStarted: byKind.values.reduce(0, +),
            chatsByKind: byKind,
            subagents: days.reduce(0) { $0 + $1.subagentsStarted },
            dictations: days.reduce(0) { $0 + $1.dictations },
            dictationAudioSeconds: days.reduce(0) { $0 + $1.dictationAudioSeconds },
            dictationWords: days.reduce(0) { $0 + $1.dictationWords },
            dictationModes: modes.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { (name: $0.key, count: $0.value) },
            commits: commitsByProject.values.reduce(0, +),
            pullRequests: prsByProject.values.reduce(0, +),
            git: git,
            limits: limitRows(database: database, now: now, calendar: calendar)
        )
    }

    // MARK: - Zeiträume

    /// Beginn und Ende (exklusiv) des Zeitraums.
    static func dateRange(
        for period: StatisticsPeriod,
        customRange: StatisticsDayRange? = nil,
        database: StatsDatabase,
        now: Date,
        calendar: Calendar
    ) -> (start: Date, end: Date) {
        let today = calendar.startOfDay(for: now)
        switch period {
        case .day:
            return (today, calendar.date(byAdding: .day, value: 1, to: today) ?? now)
        case .yesterday:
            return (calendar.date(byAdding: .day, value: -1, to: today) ?? today, today)
        case .week:
            let start = StatisticsTime.startOfWeek(for: now, calendar: calendar)
            return (start, calendar.date(byAdding: .day, value: 7, to: start) ?? now)
        case .lastWeek:
            let thisWeek = StatisticsTime.startOfWeek(for: now, calendar: calendar)
            return (calendar.date(byAdding: .day, value: -7, to: thisWeek) ?? thisWeek, thisWeek)
        case .month:
            let interval = calendar.dateInterval(of: .month, for: now)
            return (interval?.start ?? today, interval?.end ?? now)
        case .lastMonth:
            let thisMonth = calendar.dateInterval(of: .month, for: now)?.start ?? today
            let previous = calendar.date(byAdding: .month, value: -1, to: thisMonth) ?? thisMonth
            return (previous, thisMonth)
        case .custom:
            return (customRange ?? .lastThirtyDays(now: now, calendar: calendar)).interval(calendar: calendar)
        case .all:
            let first = database.days.keys.sorted().first.flatMap { StatisticsTime.date(fromDayKey: $0, calendar: calendar) }
            let start = calendar.dateInterval(of: .month, for: first ?? now)?.start ?? today
            return (start, calendar.date(byAdding: .day, value: 1, to: today) ?? now)
        }
    }

    /// Vergleichszeitraum direkt davor: Vortag, Vorwoche, Vormonat; beim
    /// freien Zeitraum gleich viele Tage davor. `end` ist die letzte Sekunde.
    static func previousRange(
        for period: StatisticsPeriod,
        range: (start: Date, end: Date),
        calendar: Calendar
    ) -> (start: Date, end: Date)? {
        let start = range.start
        let prevStart: Date?
        switch period {
        case .day, .yesterday: prevStart = calendar.date(byAdding: .day, value: -1, to: start)
        case .week, .lastWeek: prevStart = calendar.date(byAdding: .weekOfYear, value: -1, to: start)
        case .month, .lastMonth: prevStart = calendar.date(byAdding: .month, value: -1, to: start)
        case .custom:
            let days = calendar.dateComponents([.day], from: start, to: range.end).day ?? 0
            prevStart = days > 0 ? calendar.date(byAdding: .day, value: -days, to: start) : nil
        case .all: return nil
        }
        guard let prevStart,
              let prevEnd = calendar.date(byAdding: .second, value: -1, to: start) else { return nil }
        return (prevStart, prevEnd)
    }

    /// Zeigt der freie Zeitraum Stunden, weil er nur einen Tag umfasst?
    static func customUsesHours(range: (start: Date, end: Date), calendar: Calendar) -> Bool {
        calendar.dateComponents([.day], from: range.start, to: range.end).day == 1
    }

    /// Zeigt der freie Zeitraum Monate statt Tage?
    static func customUsesMonths(range: (start: Date, end: Date), calendar: Calendar) -> Bool {
        let days = calendar.dateComponents([.day], from: range.start, to: range.end).day ?? 0
        return days > StatisticsDayRange.maximumDailyBuckets
    }

    /// Alle Tagesschlüssel von `start` bis einschließlich des Tags von `end`.
    static func keys(from start: Date, through end: Date, calendar: Calendar) -> [String] {
        var result: [String] = []
        var cursor = calendar.startOfDay(for: start)
        let last = calendar.startOfDay(for: end)
        var guardCount = 0
        while cursor <= last, guardCount < 3700 {
            result.append(StatisticsTime.dayKey(for: cursor, calendar: calendar))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
            guardCount += 1
        }
        return result
    }

    // MARK: - Balken

    static func buckets(
        for period: StatisticsPeriod,
        database: StatsDatabase,
        range: (start: Date, end: Date),
        now: Date,
        calendar: Calendar,
        locale: Locale
    ) -> [Bucket] {
        switch period {
        case .day, .yesterday:
            return hourBuckets(database: database, dayStart: range.start, now: now, calendar: calendar)
        case .custom where customUsesHours(range: range, calendar: calendar):
            return hourBuckets(database: database, dayStart: range.start, now: now, calendar: calendar)
        case .custom where customUsesMonths(range: range, calendar: calendar):
            return monthBuckets(database: database, range: range, now: now, calendar: calendar, locale: locale)
        case .all:
            return monthBuckets(database: database, range: range, now: now, calendar: calendar, locale: locale)
        case .week, .lastWeek, .month, .lastMonth, .custom:
            let keys = keys(from: range.start, through: calendar.date(byAdding: .second, value: -1, to: range.end) ?? range.end, calendar: calendar)
            let todayKey = StatisticsTime.dayKey(for: now, calendar: calendar)
            let weekdayFormatter = DateFormatter()
            weekdayFormatter.locale = locale
            weekdayFormatter.setLocalizedDateFormatFromTemplate("EEEEEE")
            let detailFormatter = DateFormatter()
            detailFormatter.locale = locale
            detailFormatter.setLocalizedDateFormatFromTemplate("EEEEdMMM")
            return keys.enumerated().map { index, key in
                let date = StatisticsTime.date(fromDayKey: key, calendar: calendar) ?? now
                let dayNumber = calendar.component(.day, from: date)
                let label: String
                if keys.count <= 7 {
                    label = weekdayFormatter.string(from: date)
                } else {
                    label = dayNumber == 1 || dayNumber % 5 == 0 ? "\(dayNumber)" : ""
                }
                let day = database.days[key]
                return Bucket(
                    id: index,
                    label: label,
                    detail: detailFormatter.string(from: date),
                    activeSeconds: day?.activeSeconds ?? 0,
                    agentSeconds: day?.agentWorkingSeconds ?? 0,
                    isFuture: key > todayKey
                )
            }
        }
    }

    /// 24 Balken eines Tages. In der Zukunft liegen nur Stunden von heute.
    private static func hourBuckets(
        database: StatsDatabase,
        dayStart: Date,
        now: Date,
        calendar: Calendar
    ) -> [Bucket] {
        let day = database.days[StatisticsTime.dayKey(for: dayStart, calendar: calendar)]
        let isToday = calendar.isDate(dayStart, inSameDayAs: now)
        let currentHour = calendar.component(.hour, from: now)
        return (0..<24).map { hour in
            Bucket(
                id: hour,
                label: hour % 6 == 0 ? "\(hour)" : "",
                detail: "\(hour)–\(hour + 1)",
                activeSeconds: day?.hourlyActiveSeconds[safe: hour] ?? 0,
                agentSeconds: day?.hourlyAgentSeconds[safe: hour] ?? 0,
                isFuture: isToday && hour > currentHour
            )
        }
    }

    /// Ein Balken je Kalendermonat, nur die Tage innerhalb von `range` bis heute.
    private static func monthBuckets(
        database: StatsDatabase,
        range: (start: Date, end: Date),
        now: Date,
        calendar: Calendar,
        locale: Locale
    ) -> [Bucket] {
        let monthFormatter = DateFormatter()
        monthFormatter.locale = locale
        monthFormatter.setLocalizedDateFormatFromTemplate("MMM")
        let detailFormatter = DateFormatter()
        detailFormatter.locale = locale
        detailFormatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        let lastMoment = min(range.end.addingTimeInterval(-1), now)
        var result: [Bucket] = []
        var cursor = range.start
        var index = 0
        while cursor <= lastMoment, index < 240 {
            guard let interval = calendar.dateInterval(of: .month, for: cursor) else { break }
            let from = max(interval.start, range.start)
            let through = min(interval.end.addingTimeInterval(-1), lastMoment)
            let monthDays = keys(from: from, through: through, calendar: calendar).compactMap { database.days[$0] }
            result.append(Bucket(
                id: index,
                label: monthFormatter.string(from: interval.start),
                detail: detailFormatter.string(from: interval.start),
                activeSeconds: monthDays.reduce(0) { $0 + $1.activeSeconds },
                agentSeconds: monthDays.reduce(0) { $0 + $1.agentWorkingSeconds },
                isFuture: false
            ))
            cursor = interval.end
            index += 1
        }
        return result
    }

    // MARK: - Limits

    static func limitRows(database: StatsDatabase, now: Date, calendar: Calendar) -> [LimitRow] {
        let thisWeek = StatisticsTime.startOfWeek(for: now, calendar: calendar)
        let weekKeys: [String] = (0..<8).reversed().compactMap { back in
            calendar.date(byAdding: .weekOfYear, value: -back, to: thisWeek).map {
                StatisticsTime.dayKey(for: $0, calendar: calendar)
            }
        }
        return database.limits.map { account, history in
            let peaks = weekKeys.map { history.weeklyPeaks[$0] }
            return LimitRow(
                account: account,
                provider: history.provider,
                plan: history.plan,
                current: history.current,
                weeklyPeaks: peaks,
                weeksAtLimit: peaks.compactMap { $0 }.filter { $0 >= 99.5 }.count
            )
        }
        .sorted { lhs, rhs in
            if lhs.provider != rhs.provider { return lhs.provider == "claude" }
            if lhs.account == "main" { return true }
            if rhs.account == "main" { return false }
            return lhs.account.localizedCaseInsensitiveCompare(rhs.account) == .orderedAscending
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
