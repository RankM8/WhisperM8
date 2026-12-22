import Foundation

// MARK: - Linear als Ticket-Quelle

/// Die einzige Stelle, die Linear kennt. Übersetzt GraphQL-Antworten in die
/// Modelle des Boards und Aufträge des Boards in Linears Änderungen.
struct LinearTicketSource: TicketSource {
    var client: LinearGraphQLClient
    var now: () -> Date = Date.init
    /// Seiten zu je 100 offenen Tickets; darüber wird abgeschnitten.
    var maxPages = 5

    // MARK: Abfragen

    /// Verschachtelte Listen tragen eigene Grenzen, sonst rechnet Linear je
    /// Liste mit 50 Einträgen und die Abfrage wird zu teuer.
    static let ticketFields = """
    id identifier title description priority url updatedAt
    state { id name type position }
    project { name }
    projectMilestone { name }
    assignee { id name }
    labels(first: 20) { nodes { name } }
    attachments(first: 20) { nodes { id title subtitle url metadata creator { name } } }
    inverseRelations(first: 20) { nodes { type issue { state { type } } } }
    parent { identifier }
    """

    /// Felder für das Board, das im Takt geholt wird: kleinere Listen als beim
    /// einzelnen Ticket. Von den Anhängen zählen nur die Verknüpfungen mit
    /// Chats (`$prefix`), die Karte zeigt höchstens zwei Labels, und für
    /// „blockiert“ reicht eine Handvoll Beziehungen. Die Anhänge kommen in
    /// fester Reihenfolge, zuletzt geänderte zuerst: Hat ein Ticket mehr als
    /// acht Verknüpfungen, fehlen die ältesten, nie die aktive.
    static let boardFields = """
    id identifier title description priority url updatedAt
    state { id name type position }
    project { name }
    projectMilestone { name }
    assignee { id name }
    labels(first: 8) { nodes { name } }
    attachments(first: 8, orderBy: updatedAt, filter: { url: { startsWith: $prefix } }) { nodes { id title subtitle url metadata creator { name } } }
    inverseRelations(first: 6) { nodes { type issue { state { type } } } }
    parent { identifier }
    """

    static let closedTypes = ["completed", "canceled", "duplicate"]

    func board(team: String) async throws -> TicketBoardSnapshot {
        let head = try await client.run("""
        query($team: String!, $closed: [String!]!, $prefix: String!) {
          viewer { id }
          teams(first: 1, filter: { key: { eq: $team } }) { nodes { id key states(first: 50) { nodes { id name type position } } } }
          closed: issues(first: 100, orderBy: updatedAt, filter: {
            team: { key: { eq: $team } }, state: { type: { in: $closed } },
            attachments: { some: { url: { startsWith: $prefix } } }
          }) { nodes { \(Self.boardFields) } }
        }
        """, variables: ["team": team, "closed": Self.closedTypes, "prefix": TicketChatLinkFormat.urlPrefix])
        guard let teamNode = Self.nodes(head["teams"]).first else {
            throw TicketSourceError.notFound("Team \(team)")
        }
        var tickets = Self.nodes(head["closed"]).compactMap(Self.ticket)

        var isComplete = false
        var cursor: String?
        for _ in 0..<maxPages {
            var variables: [String: Any] = ["team": team, "closed": Self.closedTypes, "prefix": TicketChatLinkFormat.urlPrefix]
            if let cursor { variables["after"] = cursor }
            let page = try await client.run("""
            query($team: String!, $closed: [String!]!, $prefix: String!, $after: String) {
              issues(first: 100, after: $after, filter: {
                team: { key: { eq: $team } }, state: { type: { nin: $closed } }
              }) { nodes { \(Self.boardFields) } pageInfo { hasNextPage endCursor } }
            }
            """, variables: variables)
            let issues = page["issues"] as? [String: Any] ?? [:]
            tickets.append(contentsOf: Self.nodes(issues).compactMap(Self.ticket))
            let info = issues["pageInfo"] as? [String: Any] ?? [:]
            // Ohne klare Auskunft gilt der Abzug als unvollständig.
            isComplete = info["hasNextPage"] as? Bool == false
            guard info["hasNextPage"] as? Bool == true, let next = info["endCursor"] as? String else { break }
            cursor = next
        }
        let viewerID = (head["viewer"] as? [String: Any])?["id"] as? String
        return TicketBoardSnapshot(team: team, statuses: Self.statuses(teamNode["states"]), tickets: tickets, fetchedAt: now(),
                                   viewerID: viewerID, isComplete: isComplete)
    }

    // MARK: Verzeichnis der Verknüpfungen (WM8-145)

    /// Eine Anfrage je Seite. Gemessen am 30.11.2026 in zwei Workspaces: eine
    /// Seite, 36 Punkte. Mit dem Untertitel als zweitem Filter kostet es
    /// dasselbe, aber die beendeten Verknüpfungen fehlten. An ihnen ist zu
    /// erkennen, dass ein Chat abgegeben hat.
    func linkedTickets() async throws -> TicketLinkedTickets {
        var tickets: [Ticket] = []
        var isComplete = false
        var cursor: String?
        for _ in 0..<maxPages {
            var variables: [String: Any] = ["closed": Self.closedTypes, "prefix": TicketChatLinkFormat.urlPrefix]
            if let cursor { variables["after"] = cursor }
            let page = try await client.run("""
            query($closed: [String!]!, $prefix: String!, $after: String) {
              issues(first: 100, after: $after, filter: {
                state: { type: { nin: $closed } }, attachments: { some: { url: { startsWith: $prefix } } }
              }) { nodes { \(Self.boardFields) } pageInfo { hasNextPage endCursor } }
            }
            """, variables: variables)
            guard let issues = page["issues"] as? [String: Any] else { throw TicketSourceError.invalidResponse("issues") }
            tickets.append(contentsOf: Self.nodes(issues).compactMap(Self.ticket))
            let info = issues["pageInfo"] as? [String: Any] ?? [:]
            isComplete = info["hasNextPage"] as? Bool == false
            guard info["hasNextPage"] as? Bool == true, let next = info["endCursor"] as? String else { break }
            cursor = next
        }
        return TicketLinkedTickets(tickets: tickets, isComplete: isComplete)
    }

    // MARK: Ansichten (WM8-125)

    static let viewFields = "id name slugId modelName shared team { key } viewPreferencesValues { issueGrouping viewOrdering showSubIssues }"
    /// So viele Ansichten des Workspaces liest der Katalog höchstens (eine Seite).
    static let allViewsLimit = 250

    /// Eine Anfrage: Favoriten mit ihren Ansichten, dazu die „Als Nächstes“-
    /// Ansichten (Standard, auch wenn sie kein Favorit ist). Gemessen am
    /// 16.11.2026 rund 300 Punkte. Seit WM8-168 kommen in derselben Anfrage
    /// alle übrigen Ansichten (`allViews`, eine Seite bis 250) für die Auswahl
    /// „Ansichten“ dazu; nach Linears Rechnung (Knoten × Felder) höchstens
    /// rund 2.500 Punkte mehr, also weiter weit unter der Grenze je Anfrage.
    /// Der Katalog gilt zehn Minuten (`TicketBoardStore.catalogLifetime`).
    func views() async throws -> TicketViewCatalog {
        let data = try await client.run("""
        {
          viewer { name }
          organization { urlKey }
          favorites(first: 100) { nodes { sortOrder parent { sortOrder } customView { \(Self.viewFields) } } }
          customViews(first: 50, filter: { or: [{ name: { startsWithIgnoreCase: "Als Nächstes" } }, { name: { startsWithIgnoreCase: "Next" } }, { name: { startsWithIgnoreCase: "Up next" } }] }) { nodes { \(Self.viewFields) } }
          allViews: customViews(first: \(Self.allViewsLimit)) { nodes { \(Self.viewFields) } }
        }
        """)
        let urlKey = (data["organization"] as? [String: Any])?["urlKey"] as? String
        let favorites = Self.nodes(data["favorites"])
            .compactMap { node -> (order: (Double, Double), view: TicketView)? in
                guard let view = (node["customView"] as? [String: Any]).flatMap({ Self.view($0, urlKey: urlKey) }) else { return nil }
                let own = (node["sortOrder"] as? NSNumber)?.doubleValue ?? 0
                // In einem Ordner zählt erst der Platz des Ordners, dann der im Ordner.
                let folder = ((node["parent"] as? [String: Any])?["sortOrder"] as? NSNumber)?.doubleValue
                return ((folder ?? own, folder == nil ? 0 : own), view)
            }
            .sorted { $0.order < $1.order }
            .map(\.view)
        // Erst die „Als Nächstes“-Ansichten (der Standard), dann alle übrigen.
        let candidates = (Self.nodes(data["customViews"]) + Self.nodes(data["allViews"])).compactMap { Self.view($0, urlKey: urlKey) }
        let viewer = (data["viewer"] as? [String: Any])?["name"] as? String ?? ""
        return TicketViewCatalog.make(favorites: favorites, candidates: candidates, viewerName: viewer)
    }

    func tickets(inView viewID: String) async throws -> [Ticket] {
        var tickets: [Ticket] = []
        var cursor: String?
        for _ in 0..<maxPages {
            var variables: [String: Any] = ["id": viewID, "prefix": TicketChatLinkFormat.urlPrefix]
            if let cursor { variables["after"] = cursor }
            let page = try await client.run("""
            query($id: String!, $prefix: String!, $after: String) {
              customView(id: $id) { issues(first: 100, after: $after) { nodes { \(Self.boardFields) } pageInfo { hasNextPage endCursor } } }
            }
            """, variables: variables)
            guard let view = page["customView"] as? [String: Any] else { throw TicketSourceError.notFound("Ansicht") }
            let issues = view["issues"] as? [String: Any] ?? [:]
            tickets.append(contentsOf: Self.nodes(issues).compactMap(Self.ticket))
            let info = issues["pageInfo"] as? [String: Any] ?? [:]
            guard info["hasNextPage"] as? Bool == true, let next = info["endCursor"] as? String else { break }
            cursor = next
        }
        return tickets
    }

    /// Nur Ansichten über Tickets; Ansichten über Vorhaben werden kein Reiter.
    static func view(_ node: [String: Any], urlKey: String?) -> TicketView? {
        guard let id = node["id"] as? String, let name = node["name"] as? String,
              (node["modelName"] as? String ?? "Issue") == "Issue" else { return nil }
        let preferences = node["viewPreferencesValues"] as? [String: Any] ?? [:]
        let slug = node["slugId"] as? String ?? id
        return TicketView(
            id: id, name: name,
            teamKey: (node["team"] as? [String: Any])?["key"] as? String,
            grouping: TicketViewGrouping(linear: preferences["issueGrouping"] as? String),
            ordering: TicketViewOrdering(linear: preferences["viewOrdering"] as? String),
            showsSubIssues: preferences["showSubIssues"] as? Bool ?? true,
            url: urlKey.map { "https://linear.app/\($0)/view/\(slug)" },
            isShared: node["shared"] as? Bool ?? true)
    }

    func ticket(key: String) async throws -> TicketContext {
        let data: [String: Any]
        do {
            data = try await fetchTicket(key)
        } catch TicketSourceError.notFound {
            // Linear nennt nur die Art („Issue“); hier zählt die Nummer.
            throw TicketSourceError.notFound(key)
        }
        guard let node = data["issue"] as? [String: Any], let ticket = Self.ticket(node),
              let team = node["team"] as? [String: Any] else {
            throw TicketSourceError.notFound(key)
        }
        return TicketContext(ticket: ticket, team: team["key"] as? String ?? "", statuses: Self.statuses(team["states"]))
    }

    private func fetchTicket(_ key: String) async throws -> [String: Any] {
        try await client.run("""
        query($id: String!) {
          issue(id: $id) { \(Self.ticketFields) team { key states(first: 50) { nodes { id name type position } } } }
        }
        """, variables: ["id": key])
    }

    func tickets(linkedTo chatID: UUID) async throws -> [Ticket] {
        let data = try await client.run("""
        query($url: String!) {
          issues(first: 50, filter: { attachments: { some: { url: { eq: $url } } } }) { nodes { \(Self.ticketFields) } }
        }
        """, variables: ["url": TicketChatLinkFormat.url(for: chatID)])
        return Self.nodes(data["issues"]).compactMap(Self.ticket)
    }

    func person(matching query: String) async throws -> TicketPerson {
        if query == "me" {
            let data = try await client.run("{ viewer { id name } }")
            guard let viewer = data["viewer"] as? [String: Any], let person = Self.person(viewer) else {
                throw TicketSourceError.invalidResponse("viewer")
            }
            return person
        }
        // Eine ID nur mitschicken, wenn es eine ist: Linear lehnt andere Werte im ID-Filter ab.
        let byID = UUID(uuidString: query) == nil ? "" : "{ id: { eq: $q } }, "
        let data = try await client.run("""
        query($q: String!) {
          users(filter: { or: [\(byID){ name: { containsIgnoreCase: $q } }, { displayName: { containsIgnoreCase: $q } }], active: { eq: true } }) {
            nodes { id name displayName app }
          }
        }
        """, variables: ["q": query])
        let nodes = Self.nodes(data["users"]).filter { $0["app"] as? Bool != true }
        let wanted = query.lowercased()
        // „Jon“ meint Jon, auch wenn es Jonas gibt: ein exakter Treffer gewinnt.
        let exact = nodes.filter {
            ($0["id"] as? String)?.lowercased() == wanted || ($0["name"] as? String)?.lowercased() == wanted
                || ($0["displayName"] as? String)?.lowercased() == wanted
        }.compactMap(Self.person)
        if exact.count == 1 { return exact[0] }
        let people = nodes.compactMap(Self.person)
        switch people.count {
        case 1: return people[0]
        case 0: throw TicketSourceError.notFound("Person „\(query)“")
        default:
            throw TicketSourceError.ambiguous("„\(query)“ passt auf mehrere Personen: \(people.map(\.name).sorted().joined(separator: ", "))")
        }
    }

    func account() async throws -> TicketAccount {
        let data = try await client.run("{ viewer { name admin } organization { name urlKey } }")
        guard let viewer = data["viewer"] as? [String: Any], let org = data["organization"] as? [String: Any] else {
            throw TicketSourceError.invalidResponse("viewer")
        }
        let key = org["urlKey"] as? String ?? ""
        return TicketAccount(
            userName: viewer["name"] as? String ?? "",
            workspace: "\(org["name"] as? String ?? "") (linear.app/\(key))",
            workspaceKey: key.lowercased(),
            isAdmin: viewer["admin"] as? Bool ?? false
        )
    }

    /// Laufende und geplante Vorhaben-Container des Teams (in Linear: Projekte).
    func projects(team: String) async throws -> [String] {
        let data = try await client.run("""
        query($team: String!) {
          teams(first: 1, filter: { key: { eq: $team } }) { nodes { projects(first: 100) { nodes { name state } } } }
        }
        """, variables: ["team": team])
        guard let node = Self.nodes(data["teams"]).first else { throw TicketSourceError.notFound("Team \(team)") }
        return Self.nodes(node["projects"])
            .filter { !["completed", "canceled"].contains($0["state"] as? String ?? "") }
            .compactMap { $0["name"] as? String }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Lädt ein Bild hoch und liefert seine Adresse für einen Kommentar. Zwei
    /// Schritte: Linear nennt eine Adresse zum Hochladen samt Kopfzeilen, dann
    /// geht die Datei dorthin.
    func uploadImage(_ data: Data, fileName: String, contentType: String) async throws -> String {
        let answer = try await client.run("""
        mutation($type: String!, $name: String!, $size: Int!) {
          fileUpload(contentType: $type, filename: $name, size: $size) {
            success uploadFile { uploadUrl assetUrl headers { key value } }
          }
        }
        """, variables: ["type": contentType, "name": fileName, "size": data.count])
        guard let upload = answer["fileUpload"] as? [String: Any], upload["success"] as? Bool != false,
              let file = upload["uploadFile"] as? [String: Any],
              let uploadURL = (file["uploadUrl"] as? String).flatMap(URL.init(string:)), uploadURL.scheme == "https",
              let assetURL = file["assetUrl"] as? String else {
            throw TicketSourceError.invalidResponse("fileUpload")
        }
        var request = URLRequest(url: uploadURL)
        request.httpMethod = "PUT"
        request.timeoutInterval = 60
        request.httpBody = data
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("public, max-age=31536000", forHTTPHeaderField: "Cache-Control")
        for header in (file["headers"] as? [[String: Any]]) ?? [] {
            if let key = header["key"] as? String, let value = header["value"] as? String {
                request.setValue(value, forHTTPHeaderField: key)
            }
        }
        let status: Int
        do {
            (_, status) = try await client.transport(request)
        } catch {
            throw TicketSourceError.network("Hochladen")
        }
        guard (200..<300).contains(status) else { throw TicketSourceError.rejected("Hochladen abgelehnt (HTTP \(status))") }
        return assetURL
    }

    /// So viele Teams liefert `teams()` höchstens. Wer daraus „dieses Team gibt
    /// es nicht“ liest, darf das nur unterhalb dieser Grenze.
    static let teamListLimit = 100

    func teams() async throws -> [String] {
        let data = try await client.run("{ teams(first: \(Self.teamListLimit)) { nodes { key } } }")
        return Self.nodes(data["teams"]).compactMap { ($0["key"] as? String)?.uppercased() }.sorted()
    }

    // MARK: Änderungen

    func setStatus(ticketID: String, statusID: String) async throws {
        try await update(ticketID, ["stateId": statusID])
    }

    func setDescription(ticketID: String, description: String) async throws {
        try await update(ticketID, ["description": description])
    }

    func assign(ticketID: String, personID: String?) async throws {
        try await update(ticketID, ["assigneeId": personID ?? NSNull()])
    }

    private func update(_ ticketID: String, _ input: [String: Any]) async throws {
        _ = try await client.run(
            "mutation($id: String!, $in: IssueUpdateInput!) { issueUpdate(id: $id, input: $in) { success } }",
            variables: ["id": ticketID, "in": input])
    }

    func saveLink(ticketID: String, chat: TicketChat, active: Bool, at date: Date) async throws {
        // Linear führt je Adresse und Ticket einen Anhang: derselbe Aufruf
        // legt an oder frischt auf.
        _ = try await client.run(
            "mutation($in: AttachmentCreateInput!) { attachmentCreate(input: $in) { success } }",
            variables: ["in": [
                "issueId": ticketID,
                "url": TicketChatLinkFormat.url(for: chat.id),
                "title": TicketChatLinkFormat.title(for: chat),
                "subtitle": active ? TicketChatLinkFormat.activeSubtitle(for: chat, at: date)
                    : TicketChatLinkFormat.endedSubtitle(at: date),
                "metadata": TicketChatLinkFormat.metadata(for: chat, active: active, at: date),
            ] as [String: Any]])
    }

    func removeLink(id: String) async throws {
        _ = try await client.run("mutation($id: String!) { attachmentDelete(id: $id) { success } }", variables: ["id": id])
    }

    func addComment(ticketID: String, body: String) async throws {
        _ = try await client.run(
            "mutation($in: CommentCreateInput!) { commentCreate(input: $in) { success } }",
            variables: ["in": ["issueId": ticketID, "body": body]])
    }

    func create(_ draft: TicketDraft) async throws -> Ticket {
        let lookup = try await client.run("""
        query($team: String!) {
          teams(first: 1, filter: { key: { eq: $team } }) { nodes {
            id states(first: 50) { nodes { id name type position } }
            labels(first: 100) { nodes { id name } }
            projects(first: 100) { nodes { id name } }
          } }
          issueLabels(first: 100, filter: { team: { null: true } }) { nodes { id name } }
        }
        """, variables: ["team": draft.team])
        guard let team = Self.nodes(lookup["teams"]).first, let teamID = team["id"] as? String else {
            throw TicketSourceError.notFound("Team \(draft.team)")
        }
        var input: [String: Any] = ["teamId": teamID, "title": draft.title, "description": draft.description]
        if let priority = draft.priority { input["priority"] = priority }
        if let assignee = draft.assigneeID { input["assigneeId"] = assignee }
        if let name = draft.statusName {
            guard let status = Self.statuses(team["states"]).first(where: { $0.name.lowercased() == name.lowercased() }) else {
                throw TicketSourceError.notFound("Status „\(name)“")
            }
            input["stateId"] = status.id
        }
        if let name = draft.project {
            guard let id = Self.id(named: name, in: Self.nodes(team["projects"])) else {
                throw TicketSourceError.notFound("Vorhaben „\(name)“")
            }
            input["projectId"] = id
        }
        if !draft.labels.isEmpty {
            let known = Self.nodes(team["labels"]) + Self.nodes(lookup["issueLabels"])
            input["labelIds"] = try draft.labels.map { name -> String in
                guard let id = Self.id(named: name, in: known) else { throw TicketSourceError.notFound("Label „\(name)“") }
                return id
            }
        }
        let data = try await client.run(
            "mutation($in: IssueCreateInput!) { issueCreate(input: $in) { issue { \(Self.ticketFields) } } }",
            variables: ["in": input])
        guard let created = (data["issueCreate"] as? [String: Any])?["issue"] as? [String: Any],
              let ticket = Self.ticket(created) else {
            throw TicketSourceError.invalidResponse("issueCreate")
        }
        return ticket
    }

    func changeLabels(ticketID: String, team: String, add: [String], remove: [String]) async throws {
        guard !add.isEmpty || !remove.isEmpty else { return }
        let lookup = try await client.run("""
        query($team: String!) {
          teams(first: 1, filter: { key: { eq: $team } }) { nodes { labels(first: 100) { nodes { id name } } } }
          issueLabels(first: 100, filter: { team: { null: true } }) { nodes { id name } }
        }
        """, variables: ["team": team])
        let known = Self.nodes(Self.nodes(lookup["teams"]).first?["labels"]) + Self.nodes(lookup["issueLabels"])
        func labelID(_ name: String) throws -> String {
            guard let id = Self.id(named: name, in: known) else { throw TicketSourceError.notFound("Label „\(name)“") }
            return id
        }
        for name in add {
            _ = try await client.run(
                "mutation($id: String!, $label: String!) { issueAddLabel(id: $id, labelId: $label) { success } }",
                variables: ["id": ticketID, "label": try labelID(name)])
        }
        for name in remove {
            _ = try await client.run(
                "mutation($id: String!, $label: String!) { issueRemoveLabel(id: $id, labelId: $label) { success } }",
                variables: ["id": ticketID, "label": try labelID(name)])
        }
    }

    /// Eine Anfrage je geöffnetem Ticket: bis zu 100 Kommentare samt
    /// Verfasser. Bilder und Anhänge holt das Board nicht (ihre Adressen
    /// verfallen nach Minuten); sie stehen nur als Verweis da.
    static let commentPageSize = 100

    func comments(ticketID: String) async throws -> TicketComments {
        let data = try await client.run("""
        query($id: String!, $first: Int!) {
          issue(id: $id) { comments(first: $first) { nodes { id body createdAt parent { id } user { name } } pageInfo { hasNextPage } } }
        }
        """, variables: ["id": ticketID, "first": Self.commentPageSize])
        guard let issue = data["issue"] as? [String: Any] else { throw TicketSourceError.notFound(ticketID) }
        return Self.comments(issue["comments"])
    }

    // MARK: Übersetzung (pur, mit Fixtures getestet)

    static func comments(_ value: Any?) -> TicketComments {
        let items = nodes(value).compactMap { node -> TicketComment? in
            guard let id = node["id"] as? String else { return nil }
            return TicketComment(
                id: id,
                author: (node["user"] as? [String: Any])?["name"] as? String ?? "",
                createdAt: (node["createdAt"] as? String).flatMap(date),
                body: node["body"] as? String ?? "",
                isReply: node["parent"] is [String: Any])
        }
        let info = (value as? [String: Any])?["pageInfo"] as? [String: Any] ?? [:]
        // Neueste zuerst, gleich in welcher Reihenfolge Linear liefert.
        let sorted = items.sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
        return TicketComments(items: sorted, hasMore: info["hasNextPage"] as? Bool == true)
    }


    static func nodes(_ value: Any?) -> [[String: Any]] {
        ((value as? [String: Any])?["nodes"] as? [[String: Any]]) ?? []
    }

    static func id(named name: String, in nodes: [[String: Any]]) -> String? {
        nodes.first { ($0["name"] as? String)?.lowercased() == name.lowercased() }?["id"] as? String
    }

    static func person(_ node: [String: Any]) -> TicketPerson? {
        guard let id = node["id"] as? String, let name = node["name"] as? String else { return nil }
        return TicketPerson(id: id, name: name)
    }

    /// Linear kennt neben den sechs Arten noch `duplicate`; für das Board ist
    /// das ein verworfenes Ticket.
    static func kind(_ raw: String) -> TicketStatusKind {
        raw == "duplicate" ? .canceled : (TicketStatusKind(rawValue: raw) ?? .backlog)
    }

    static func status(_ node: [String: Any]) -> TicketStatus? {
        guard let id = node["id"] as? String, let name = node["name"] as? String else { return nil }
        return TicketStatus(id: id, name: name, kind: kind(node["type"] as? String ?? ""),
                            position: (node["position"] as? NSNumber)?.doubleValue ?? 0)
    }

    static func statuses(_ value: Any?) -> [TicketStatus] {
        nodes(value).compactMap(status).sorted { ($0.kind.boardOrder, $0.position) < ($1.kind.boardOrder, $1.position) }
    }

    static func link(_ node: [String: Any]) -> TicketChatLink? {
        guard let id = node["id"] as? String, let url = node["url"] as? String,
              let chatID = TicketChatLinkFormat.chatID(fromURL: url) else { return nil }
        // Fremde Anhänge mit unserer Adresse zählen nicht: Die Marke muss stimmen.
        let metadata = node["metadata"] as? [String: Any] ?? [:]
        guard metadata["source"] as? String == TicketChatLinkFormat.source else { return nil }
        let subtitle = node["subtitle"] as? String ?? ""
        return TicketChatLink(
            id: id, chatID: chatID, isActive: TicketChatLinkFormat.isActive(subtitle: subtitle),
            title: node["title"] as? String ?? "", subtitle: subtitle,
            creatorName: (node["creator"] as? [String: Any])?["name"] as? String,
            since: (metadata["since"] as? String).flatMap(TicketChatLinkFormat.date))
    }

    static func ticket(_ node: [String: Any]) -> Ticket? {
        guard let id = node["id"] as? String, let key = node["identifier"] as? String,
              let state = (node["state"] as? [String: Any]).flatMap(status) else { return nil }
        let blocked = nodes(node["inverseRelations"]).contains { relation in
            guard relation["type"] as? String == "blocks" else { return false }
            let type = ((relation["issue"] as? [String: Any])?["state"] as? [String: Any])?["type"] as? String ?? ""
            return !closedTypes.contains(type)
        }
        return Ticket(
            id: id, key: key,
            title: node["title"] as? String ?? "",
            description: node["description"] as? String ?? "",
            priority: (node["priority"] as? NSNumber)?.intValue ?? 0,
            status: state,
            project: (node["project"] as? [String: Any])?["name"] as? String,
            milestone: (node["projectMilestone"] as? [String: Any])?["name"] as? String,
            assignee: (node["assignee"] as? [String: Any]).flatMap(person),
            labels: nodes(node["labels"]).compactMap { $0["name"] as? String },
            links: nodes(node["attachments"]).compactMap(link),
            isBlocked: blocked,
            url: node["url"] as? String,
            updatedAt: (node["updatedAt"] as? String).flatMap(date),
            parentKey: (node["parent"] as? [String: Any])?["identifier"] as? String,
            // Roh gezählt: Anhänge ohne unsere Marke belegen auch einen Platz.
            mayMissLinks: nodes(node["attachments"]).count >= TicketTitleCheck.loadedLinksLimit)
    }

    /// Linear schreibt Zeiten mit Millisekunden (`2026-11-14T03:57:12.345Z`).
    static func date(_ raw: String) -> Date? {
        fractionalDates.date(from: raw) ?? plainDates.date(from: raw)
    }

    /// Je Abruf hunderte Tickets: die Formatierer nur einmal bauen.
    private static let fractionalDates: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainDates = ISO8601DateFormatter()
}
