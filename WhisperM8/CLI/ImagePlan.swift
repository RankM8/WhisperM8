import Foundation
import ImageIO

/// Was `whisperm8 image` erzeugen soll, ein einzelnes Bild oder eine Runde aus
/// einer Plandatei. Alles wird vor dem ersten Start geprüft: Ein falscher Pfad
/// oder eine Vorlage zu viel soll nicht erst nach einer Minute auffallen.
struct ImageJob: Equatable {
    var name: String
    var prompt: String
    var references: [String]
}

struct ImageOptions: Equatable {
    var prompt: String?
    var plan: String?
    var references: [String] = []
    var only: [String] = []
    var output: String?
    var name: String?
    var parallel = ImageLimits.parallel
    var show = true
    var json = false
}

enum ImageLimits {
    /// Mehr Vorlagen lehnt der Bilddienst je Bild ab.
    static let references = 5
    static let referenceBytes = 20 * 1024 * 1024
    static let images = 24
    static let parallel = 12
    /// So lange darf ein Aufruf ohne jede Rückmeldung bleiben.
    static let silence: TimeInterval = 240
}

struct ImagePlanError: Error, Equatable {
    var problems: [String]
}

enum ImagePlan {
    private struct File: Decodable {
        struct Image: Decodable {
            var name: String
            var prompt: String
            var refs: [String]?
        }
        var common: String?
        var refs: [String]?
        var images: [Image]
    }

    static func parse(_ arguments: [String]) throws -> ImageOptions {
        var options = ImageOptions()
        var words: [String] = []
        var index = 0
        var literal = false
        func value(_ flag: String) throws -> String {
            index += 1
            guard index < arguments.count, !arguments[index].isEmpty else {
                throw ImagePlanError(problems: ["\(flag) braucht einen Wert"])
            }
            return arguments[index]
        }
        while index < arguments.count {
            let argument = arguments[index]
            if literal { words.append(argument) } else {
                switch argument {
                case "--": literal = true
                case "--plan": options.plan = try value(argument)
                case "--ref": options.references.append(try value(argument))
                case "--only": options.only += try value(argument).split(separator: ",").map(String.init)
                case "--out": options.output = try value(argument)
                case "--name": options.name = try value(argument)
                case "--jobs":
                    guard let count = Int(try value(argument)), (1...ImageLimits.images).contains(count) else {
                        throw ImagePlanError(problems: ["--jobs braucht eine Zahl von 1 bis \(ImageLimits.images)"])
                    }
                    options.parallel = count
                case "--no-show": options.show = false
                case "--json": options.json = true
                default:
                    guard argument == "-" || !argument.hasPrefix("-") else {
                        throw ImagePlanError(problems: ["Unbekannte Option: \(argument)"])
                    }
                    words.append(argument)
                }
            }
            index += 1
        }
        if words.count > 1 { throw ImagePlanError(problems: ["Die Beschreibung gehört als Ganzes in Anführungszeichen"]) }
        options.prompt = words.first
        if options.plan != nil, options.prompt != nil || options.name != nil || !options.references.isEmpty {
            throw ImagePlanError(problems: ["Mit --plan stehen Beschreibung, Namen und Vorlagen in der Plandatei"])
        }
        if options.plan == nil, options.prompt == nil { throw ImagePlanError(problems: ["Beschreibung oder --plan fehlt"]) }
        if options.plan == nil, !options.only.isEmpty { throw ImagePlanError(problems: ["--only gehört zu --plan"]) }
        return options
    }

    /// Pfade in der Plandatei gelten ab deren Ordner, sonst ab `cwd`.
    static func jobs(_ options: ImageOptions, prompt: String?, cwd: String) throws -> [ImageJob] {
        var jobs: [ImageJob]
        if let plan = options.plan {
            let path = absolute(plan, in: cwd)
            guard let data = FileManager.default.contents(atPath: path) else {
                throw ImagePlanError(problems: ["Plandatei nicht lesbar: \(path)"])
            }
            let file: File
            do { file = try JSONDecoder().decode(File.self, from: data) } catch {
                throw ImagePlanError(problems: ["Plandatei hat nicht den erwarteten Aufbau (siehe whisperm8 image --help): \(detail(error))"])
            }
            let folder = (path as NSString).deletingLastPathComponent
            jobs = file.images.map { image in
                ImageJob(name: image.name,
                         prompt: [file.common, image.prompt].compactMap { $0 }.map(trim).filter { !$0.isEmpty }
                            .joined(separator: "\n\n"),
                         references: ((file.refs ?? []) + (image.refs ?? [])).map { absolute($0, in: folder) })
            }
            // Ein gemeinsamer Text allein beschreibt noch kein Bild.
            let empty = file.images.filter { trim($0.prompt).isEmpty }.map(\.name)
            if !empty.isEmpty { throw ImagePlanError(problems: empty.map { "\($0): Beschreibung fehlt" }) }
            if !options.only.isEmpty {
                let unknown = options.only.filter { name in !jobs.contains { $0.name == name } }
                if !unknown.isEmpty { throw ImagePlanError(problems: unknown.map { "Nicht im Plan: \($0)" }) }
                jobs = jobs.filter { options.only.contains($0.name) }
            }
        } else {
            jobs = [ImageJob(name: options.name ?? "bild", prompt: trim(prompt ?? ""),
                             references: options.references.map { absolute($0, in: cwd) })]
        }
        let problems = check(jobs)
        if !problems.isEmpty { throw ImagePlanError(problems: problems) }
        return jobs
    }

    static func check(_ jobs: [ImageJob]) -> [String] {
        var problems: [String] = []
        if jobs.isEmpty { problems.append("Der Plan enthält kein Bild") }
        if jobs.count > ImageLimits.images { problems.append("Höchstens \(ImageLimits.images) Bilder je Lauf, geplant sind \(jobs.count)") }
        var names = Set<String>()
        var checked = Set<String>()
        for job in jobs {
            if !validName(job.name) {
                problems.append("Ungültiger Name „\(job.name)“: Buchstaben, Ziffern, Leerzeichen, Punkt, Binde- und Unterstrich, höchstens 80 Zeichen")
            } else if !names.insert(job.name.lowercased()).inserted {
                problems.append("Name doppelt: \(job.name)")
            }
            if job.prompt.isEmpty { problems.append("\(job.name): Beschreibung fehlt") }
            if job.references.count > ImageLimits.references {
                problems.append("\(job.name): höchstens \(ImageLimits.references) Vorlagen je Bild, angegeben sind \(job.references.count)")
            }
            // Eine gemeinsame Vorlage nur einmal melden, nicht für jedes Bild.
            for path in job.references where checked.insert(path).inserted {
                if let problem = referenceProblem(path) { problems.append(problem) }
            }
        }
        return problems
    }

    static func validName(_ name: String) -> Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-"))
        return (1...80).contains(name.count) && !name.hasPrefix(".") && trim(name) == name
            && name.unicodeScalars.allSatisfy(allowed.contains)
    }

    private static func referenceProblem(_ path: String) -> String? {
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &folder), !folder.boolValue else {
            return "Vorlage fehlt: \(path)"
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        if size > ImageLimits.referenceBytes { return "Vorlage über 20 MB: \(path)" }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil else { return "Vorlage ist kein lesbares Bild: \(path)" }
        return nil
    }

    static func absolute(_ path: String, in folder: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return expanded.hasPrefix("/") ? expanded : ((folder as NSString).appendingPathComponent(expanded) as NSString).standardizingPath
    }

    private static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func detail(_ error: Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _): return "Feld „\(key.stringValue)“ fehlt"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            return "falscher Typ bei „\(context.codingPath.map(\.stringValue).joined(separator: "."))“"
        default: return "kein gültiges JSON"
        }
    }
}
