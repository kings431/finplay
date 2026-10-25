import Foundation

/// One NHL game, as the league's public schedule API describes it.
struct NhlGame: Decodable, Identifiable, Hashable {
    struct Named: Decodable, Hashable {
        var value: String
        enum CodingKeys: String, CodingKey { case value = "default" }
    }
    struct Team: Decodable, Hashable {
        var abbrev: String
        var commonName: Named
        var placeName: Named
        var score: Int?
    }
    struct Broadcast: Decodable, Hashable {
        var network: String
        var countryCode: String
    }

    var id: Int
    var startTimeUTC: String
    var gameState: String
    var venue: Named?
    var awayTeam: Team
    var homeTeam: Team
    var tvBroadcasts: [Broadcast]?

    var start: Date { JellyDate.parse(startTimeUTC) ?? .distantFuture }
    var isLive: Bool { gameState == "LIVE" || gameState == "CRIT" }
    var isOver: Bool { gameState == "FINAL" || gameState == "OFF" }
}

enum Sports {
    private struct Schedule: Decodable {
        struct Day: Decodable { var games: [NhlGame] }
        var gameWeek: [Day]?
    }

    /// The week of games starting at `date` (YYYY-MM-DD).
    static func schedule(from date: String) async throws -> [NhlGame] {
        guard let url = URL(string: "https://api-web.nhle.com/v1/schedule/\(date)") else { return [] }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw APIError(status: 0, message: "The schedule is unavailable right now.") }
        return (try JSONDecoder().decode(Schedule.self, from: data).gameWeek ?? []).flatMap(\.games)
    }

    static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// A team logo from a public sports CDN; the badge underneath shows if it can't be loaded.
    static func logoURL(_ abbrev: String) -> URL? {
        let map = ["NJD": "nj", "TBL": "tb", "SJS": "sj", "LAK": "la", "UTA": "utah"]
        return URL(string: "https://a.espncdn.com/i/teamlogos/nhl/500/\(map[abbrev] ?? abbrev.lowercased()).png")
    }

    // MARK: Matching games to channels

    /// Canadian broadcasters' codes in the schedule, and what their channels are called.
    private static let networks: [String: String] = [
        "SN": #"sportsnet (east|west|pacific|ontario|one)"#, "SNE": #"sportsnet east"#, "SNW": #"sportsnet west"#, "SNP": #"sportsnet pacific"#,
        "SNO": #"sportsnet ontario"#, "SN1": #"sportsnet one"#, "SN360": #"sportsnet (et )?360"#, "TSN": #"\btsn ?[1-5]\b"#,
        "TSN1": #"\btsn ?1\b"#, "TSN2": #"\btsn ?2\b"#, "TSN3": #"\btsn ?3\b"#, "TSN4": #"\btsn ?4\b"#, "TSN5": #"\btsn ?5\b"#,
        "TVAS": #"tva sports?(?![a-z])(?! ?2)"#, "TVAS2": #"tva sports?(?![a-z]) ?2"#, "RDS": #"\brds\b(?! ?(info|2))"#, "RDSI": #"rds ?(info|2)"#,
        "RDS2": #"rds ?2"#, "NHLN": #"nhl network"#, "CBC": #"\bcbc\b(?! (news|kids))"#, "CITY": #"\bcity ?tv\b|\bcity\b"#,
    ]
    private static let expressions: [String: NSRegularExpression] = networks.compactMapValues { try? NSRegularExpression(pattern: $0) }

    /// A channel's name the way matching reads it: lower case, no lineup prefix or "HD".
    private static func plain(_ name: String) -> String {
        var text = name.lowercased()
        if let range = text.range(of: #"^[a-z]{2} ?[a-z]{2}:\s*"#, options: .regularExpression) { text.removeSubrange(range) }
        text = text.replacingOccurrences(of: "rogers", with: "")
        text = text.replacingOccurrences(of: #"\bhd\b"#, with: "", options: .regularExpression)
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    private static func airingText(_ channel: Item) -> String {
        guard let program = channel.currentProgram else { return "" }
        return [program.name, program.episodeTitle, program.overview].compactMap { $0 }.joined(separator: " ").lowercased()
    }

    struct Watch { var channel: Item; var airing: Bool }

    /// Channels a game is on, best first: any whose current programme names both teams (a game
    /// under way), then those on the game's Canadian broadcasters.
    static func watchOptions(for game: NhlGame, channels: [Item]) -> [Watch] {
        var found: [String: Watch] = [:]
        var order: [String] = []
        func add(_ channel: Item, airing: Bool) {
            if found[channel.id] == nil { order.append(channel.id) }
            found[channel.id] = Watch(channel: channel, airing: airing)
        }
        if game.isLive {
            let names = [game.awayTeam, game.homeTeam].flatMap { [$0.commonName.value, $0.placeName.value] }.map { $0.lowercased() }
            for channel in channels {
                let text = airingText(channel)
                if names.filter({ $0.count >= 4 && text.contains($0) }).count >= 2 { add(channel, airing: true) }
            }
        }
        for broadcast in (game.tvBroadcasts ?? []) where broadcast.countryCode == "CA" {
            guard let expression = expressions[broadcast.network.uppercased()] else { continue }
            for channel in channels where found[channel.id] == nil {
                let name = plain(channel.name)
                if expression.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil { add(channel, airing: false) }
            }
        }
        return order.compactMap { found[$0] }
    }
}
