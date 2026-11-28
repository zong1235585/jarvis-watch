import Foundation
#if canImport(Contacts)
import Contacts
#endif

struct DialPhone: Equatable, Sendable {
    let label: String
    let number: String
    let sanitized: String

    init(label: String = "", number: String, sanitized: String? = nil) {
        self.label = label
        self.number = number
        self.sanitized = sanitized ?? PhoneMatcher.sanitizePhone(number)
    }
}

struct DialContact: Equatable, Sendable {
    let id: String
    let displayName: String
    let givenName: String
    let middleName: String
    let familyName: String
    let nickname: String
    let organizationName: String
    let phones: [DialPhone]

    init(
        id: String = UUID().uuidString,
        displayName: String,
        givenName: String = "",
        middleName: String = "",
        familyName: String = "",
        nickname: String = "",
        organizationName: String = "",
        phones: [DialPhone]
    ) {
        self.id = id
        self.displayName = displayName
        self.givenName = givenName
        self.middleName = middleName
        self.familyName = familyName
        self.nickname = nickname
        self.organizationName = organizationName
        self.phones = phones
    }
}

enum ContactsLoadResult: Equatable, Sendable {
    case authorized([DialContact])
    case accessDenied
    case disabledInSettings
}

enum PhoneMatchResult: Equatable, Sendable {
    case emptyTarget
    case directNumber(display: String, sanitized: String)
    case dial(DialContact, String)
    case ambiguousContacts([DialContact])
    case ambiguousNumbers(DialContact, [DialPhone])
    case notFound
}

enum PendingCallState: Equatable, Sendable {
    case chooseContact([DialContact])
    case chooseNumber(DialContact, [DialPhone])
}

enum FollowupResolution: Equatable, Sendable {
    case dial(DialContact, String)
    case needNumberChoice(DialContact, [DialPhone])
    case cancelled
    case notUnderstood
}

enum PhoneMatcher {
    private static let aliasGroups: [[String]] = [
        ["саша", "саня", "санек", "шура", "александр", "александра"],
        ["дима", "димон", "митя", "дмитрий"],
        ["женя", "евгений", "евгения"],
        ["леша", "алексей"],
        ["ваня", "иван"],
        ["петя", "петр"],
        ["коля", "николай"],
        ["сережа", "сергей"],
        ["вова", "володя", "владимир"],
        ["влад", "владислав"],
        ["миша", "михаил"],
        ["гриша", "григорий"],
        ["тема", "артем"],
        ["макс", "максим"],
        ["рома", "роман"],
        ["юра", "юрий"],
        ["паша", "павел"],
        ["андрюха", "андрей"],
        ["антоха", "антон"],
        ["денис", "ден"],
        ["даня", "даниил", "данила"],
        ["илюха", "илья"],
        ["тима", "тимофей"],
        ["гоша", "жора", "георгий"],
        ["витя", "виктор"],
        ["гена", "геннадий"],
        ["боря", "борис"],
        ["толя", "анатолий"],
        ["вася", "василий"],
        ["федя", "федор"],
        ["степа", "степан"],
        ["костя", "константин"],
        ["маша", "мария", "маруся"],
        ["даша", "дарья"],
        ["настя", "анастасия"],
        ["катя", "екатерина"],
        ["лена", "елена"],
        ["оля", "ольга"],
        ["таня", "татьяна"],
        ["наташа", "наталья", "наталия"],
        ["света", "светлана"],
        ["ира", "ирина"],
        ["юля", "юлия"],
        ["вика", "виктория"],
        ["соня", "софия", "софья"],
        ["ксюша", "ксенья", "ксения"],
        ["полина", "поля"],
        ["аня", "анна"],
        ["папа", "батя", "отец"],
        ["мама", "мать"],
        ["бабушка", "бабуля"],
        ["дедушка", "дед"],
        ["жена", "супруга"],
        ["муж", "супруг"],
    ]

    private static let aliasIndex: [String: Int] = {
        var map: [String: Int] = [:]
        for (idx, group) in aliasGroups.enumerated() {
            for word in group {
                map[word] = idx
            }
        }
        return map
    }()

    private static let cyrillicToLatin: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ж": "zh",
        "з": "z", "и": "i", "й": "y", "к": "k", "л": "l", "м": "m", "н": "n",
        "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f",
        "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch", "ъ": "",
        "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya",
    ]

    private static let russianVowels: Set<Character> = [
        "а", "е", "ё", "и", "о", "у", "ы", "э", "ю", "я",
    ]

    private static let suffixList = [
        "ому", "ему", "ого", "его", "ими", "ыми", "ами", "ями",
        "ова", "ева", "ову", "еву", "овой", "евой", "ией", "ьей",
        "ой", "ей", "ым", "им", "ий", "ый", "ое", "ее",
        "ия", "ию", "ии", "ья", "ье", "ью", "ьи",
        "а", "я", "у", "ю", "е", "и", "ы", "ь", "й",
    ]

    static func sanitizePhone(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var output = ""
        var digits = 0
        for ch in trimmed {
            if ch == "+", output.isEmpty {
                output.append("+")
            } else if ch.isASCII, ch.isNumber {
                output.append(ch)
                digits += 1
            } else if (ch == "*" || ch == "#"), !output.isEmpty {
                output.append(ch)
            }
        }
        return digits >= 3 ? output : ""
    }

    static func telURL(for number: String) -> URL? {
        let cleaned = sanitizePhone(number)
        guard !cleaned.isEmpty else { return nil }
        return URL(string: "tel:\(cleaned)")
    }

    static func directNumberTarget(_ target: String) -> (display: String, sanitized: String)? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.rangeOfCharacter(from: .letters) == nil else { return nil }
        let sanitized = sanitizePhone(trimmed)
        guard !sanitized.isEmpty else { return nil }
        return (trimmed, sanitized)
    }

    static func normalize(_ text: String) -> String {
        let folded = text.lowercased().replacingOccurrences(of: "ё", with: "е")
        var cleaned = ""
        var previousSpace = true
        for ch in folded {
            if ch.isLetter || (ch.isASCII && ch.isNumber) {
                cleaned.append(ch)
                previousSpace = false
            } else if !previousSpace {
                cleaned.append(" ")
                previousSpace = true
            }
        }
        return cleaned.trimmingCharacters(in: .whitespaces)
    }

    static func tokens(from text: String) -> [String] {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return [] }
        return normalized.split(separator: " ").map(String.init)
    }

    static func resolve(target: String, contacts: [DialContact]) -> PhoneMatchResult {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .emptyTarget }
        if let direct = directNumberTarget(trimmed) {
            return .directNumber(display: direct.display, sanitized: direct.sanitized)
        }
        let queryTokens = tokens(from: trimmed)
        guard !queryTokens.isEmpty else { return .notFound }
        let normalizedQuery = queryTokens.joined(separator: " ")

        var scored: [(contact: DialContact, score: Int)] = []
        for contact in contacts where !contact.phones.isEmpty {
            let value = score(contact: contact, queryTokens: queryTokens, normalizedQuery: normalizedQuery)
            if value > 0 {
                scored.append((contact, value))
            }
        }
        guard !scored.isEmpty else { return .notFound }
        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.contact.displayName.localizedCaseInsensitiveCompare($1.contact.displayName) == .orderedAscending
        }

        let topScore = scored[0].score
        let cutoff = max(70, topScore - 10)
        var topCandidates: [DialContact] = []
        var seenPhoneKeys: Set<String> = []
        for item in scored where item.score >= cutoff {
            let key = item.contact.phones.map(\.sanitized).sorted().joined(separator: ",")
            if !key.isEmpty && seenPhoneKeys.contains(key) {
                continue
            }
            seenPhoneKeys.insert(key)
            topCandidates.append(item.contact)
        }

        guard let winner = topCandidates.first else { return .notFound }
        if topCandidates.count > 1 {
            return .ambiguousContacts(topCandidates)
        }
        if winner.phones.count == 1 {
            return .dial(winner, winner.phones[0].sanitized)
        }
        return .ambiguousNumbers(winner, winner.phones)
    }

    private static func score(contact: DialContact, queryTokens: [String], normalizedQuery: String) -> Int {
        let phrases = [
            contact.displayName,
            "\(contact.givenName) \(contact.familyName)",
            "\(contact.familyName) \(contact.givenName)",
            contact.nickname,
            contact.organizationName,
        ].map(normalize).filter { !$0.isEmpty }

        let contactTokens = Array(Set(phrases.flatMap { $0.split(separator: " ").map(String.init) }))
        guard !contactTokens.isEmpty else { return 0 }

        var total = 0
        for qToken in queryTokens {
            var bestForToken = 0
            for cToken in contactTokens {
                let value = tokenScore(qToken, cToken)
                if value > bestForToken { bestForToken = value }
            }
            guard bestForToken > 0 else { return 0 }
            total += bestForToken
        }

        var average = total / queryTokens.count
        if phrases.contains(normalizedQuery) {
            average += 60
        } else if phrases.contains(where: { inflectedPhrases(of: $0).contains(normalizedQuery) }) {
            average += 45
        }
        let displayCount = tokens(from: contact.displayName).count
        if queryTokens.count == 1 && displayCount == 1 {
            average += 20
        }
        return average
    }

    private static func inflectedPhrases(of phrase: String) -> Set<String> {
        let parts = phrase.split(separator: " ").map(String.init)
        guard parts.count == 1, let only = parts.first else { return [phrase] }
        return inflections(of: only)
    }

    private static func tokenScore(_ query: String, _ candidate: String) -> Int {
        if query == candidate { return 100 }
        let qForms = inflections(of: query)
        let cForms = inflections(of: candidate)
        if cForms.contains(query) || qForms.contains(candidate) { return 95 }
        if !stems(of: query).isDisjoint(with: stems(of: candidate)) { return 90 }
        if aliasMatch(query, candidate) { return 72 }
        let qLatin = Set(stems(of: query).map(transliterate).filter { $0.count >= 2 })
        let cLatin = Set(stems(of: candidate).map(transliterate).filter { $0.count >= 2 })
        if !qLatin.isDisjoint(with: cLatin) { return 75 }
        if query.count >= 4, candidate.count >= 4 {
            let maxLen = max(query.count, candidate.count)
            let minLen = min(query.count, candidate.count)
            if maxLen - minLen <= 2, query.first == candidate.first {
                if candidate.hasPrefix(query) || query.hasPrefix(candidate) { return 76 }
                if editDistance(query, candidate) == 1 { return 62 }
            }
        }
        return 0
    }

    private static func aliasMatch(_ a: String, _ b: String) -> Bool {
        let aForms = stems(of: a).union(inflections(of: a))
        let bForms = stems(of: b).union(inflections(of: b))
        let aGroups = Set(aForms.compactMap { aliasIndex[$0] })
        let bGroups = Set(bForms.compactMap { aliasIndex[$0] })
        return !aGroups.isEmpty && !aGroups.isDisjoint(with: bGroups)
    }

    static func inflections(of token: String) -> Set<String> {
        var result: Set<String> = [token]
        let chars = Array(token)
        guard chars.count >= 3 else { return result }

        if token.hasSuffix("ия") {
            let base = String(chars.dropLast(2))
            for ext in ["ии", "ию", "ие", "ией"] { result.insert(base + ext) }
        } else if token.hasSuffix("ья") {
            let base = String(chars.dropLast(2))
            for ext in ["ье", "ью", "ьи", "ьей"] { result.insert(base + ext) }
        } else if token.hasSuffix("ая") {
            let base = String(chars.dropLast(2))
            for ext in ["ой", "ую"] { result.insert(base + ext) }
        } else if token.hasSuffix("ий"), chars.count >= 4 {
            let base = String(chars.dropLast(2))
            for ext in ["ию", "ия", "ием", "ого", "ому", "им"] { result.insert(base + ext) }
        } else if token.hasSuffix("ей"), chars.count >= 4 {
            let base = String(chars.dropLast(1))
            for ext in ["ю", "я", "ем"] { result.insert(base + ext) }
        } else if token.hasSuffix("ой") || token.hasSuffix("ый"), chars.count >= 4 {
            let base2 = String(chars.dropLast(2))
            for ext in ["ому", "ого", "ым", "ой"] { result.insert(base2 + ext) }
            if token.hasSuffix("ой") {
                let base1 = String(chars.dropLast(1))
                for ext in ["ю", "я"] { result.insert(base1 + ext) }
            }
        } else if token.hasSuffix("ова") || token.hasSuffix("ева") || token.hasSuffix("ина") {
            let base = String(chars.dropLast(1))
            for ext in ["ой", "у", "ы", "е"] { result.insert(base + ext) }
        } else if token.hasSuffix("а") {
            let base = String(chars.dropLast(1))
            for ext in ["е", "у", "ы", "и", "ой"] { result.insert(base + ext) }
        } else if token.hasSuffix("я") {
            let base = String(chars.dropLast(1))
            for ext in ["е", "ю", "и", "ей"] { result.insert(base + ext) }
        } else if token.hasSuffix("ь") {
            let base = String(chars.dropLast(1))
            for ext in ["ю", "я", "и", "ем"] { result.insert(base + ext) }
        } else if let last = chars.last, !russianVowels.contains(last) {
            for ext in ["у", "а", "ом"] { result.insert(token + ext) }
            let secondLast = chars[chars.count - 2]
            if chars.count >= 4 && (secondLast == "е" || secondLast == "о") {
                var fleeting = chars
                fleeting.remove(at: chars.count - 2)
                let base = String(fleeting)
                for ext in ["у", "а", "ом"] { result.insert(base + ext) }
            }
        }
        return result
    }

    static func stems(of token: String) -> Set<String> {
        var out: Set<String> = [token]
        for suffix in suffixList where token.hasSuffix(suffix) {
            let stemCount = token.count - suffix.count
            guard stemCount >= 2 else { continue }
            out.insert(String(token.dropLast(suffix.count)))
        }
        return out
    }

    private static func transliterate(_ token: String) -> String {
        var out = ""
        for ch in token {
            if let mapped = cyrillicToLatin[ch] {
                out.append(mapped)
            } else if ch.isASCII {
                out.append(ch)
            }
        }
        return out
            .replacingOccurrences(of: "x", with: "ks")
            .replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: "c", with: "k")
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let left = Array(a)
        let right = Array(b)
        var prev = Array(0...right.count)
        for i in 1...left.count {
            var curr = [i] + Array(repeating: 0, count: right.count)
            for j in 1...right.count {
                let cost = left[i - 1] == right[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            prev = curr
        }
        return prev[right.count]
    }
}

enum PendingCallResolution {
    private static let cancelMarkers = [
        "отмена", "отмени", "отменить", "не надо", "не звони", "стоп", "хватит", "никому", "забудь",
    ]

    private static let ordinalPrefixes: [(prefix: String, index: Int)] = [
        ("перв", 0), ("втор", 1), ("трет", 2), ("четверт", 3), ("пят", 4),
    ]

    private static let cardinalTokens: [String: Int] = [
        "1": 0, "один": 0, "одним": 0, "одному": 0,
        "2": 1, "два": 1, "двум": 1, "вторым": 1,
        "3": 2, "три": 2, "трем": 2,
        "4": 3, "четыре": 3, "четырем": 3,
        "5": 4, "пять": 4, "пяти": 4,
    ]

    private static let labelAliases: [(query: String, labelMatches: [String])] = [
        ("мобил", ["мобил", "mobile", "сотов", "cell"]),
        ("сотов", ["мобил", "mobile", "сотов", "cell"]),
        ("домаш", ["домаш", "home"]),
        ("рабоч", ["рабоч", "work"]),
        ("работ", ["рабоч", "work"]),
        ("основ", ["основ", "main"]),
        ("главн", ["основ", "main"]),
        ("айфон", ["iphone"]),
        ("iphone", ["iphone"]),
    ]

    static func resolve(_ transcript: String, for state: PendingCallState) -> FollowupResolution {
        let normalized = PhoneMatcher.normalize(transcript)
        guard !normalized.isEmpty else { return .notUnderstood }
        if cancelMarkers.contains(where: { normalized.contains($0) }) {
            return .cancelled
        }

        let tokens = normalized.split(separator: " ").map(String.init)
        switch state {
        case .chooseContact(let candidates):
            if let index = ordinalIndex(tokens: tokens, normalized: normalized, count: candidates.count) {
                return pick(contact: candidates[index])
            }
            switch PhoneMatcher.resolve(target: transcript, contacts: candidates) {
            case .dial(let contact, let sanitized):
                return .dial(contact, sanitized)
            case .ambiguousNumbers(let contact, let phones):
                return .needNumberChoice(contact, phones)
            default:
                return .notUnderstood
            }

        case .chooseNumber(let contact, let phones):
            if let index = ordinalIndex(tokens: tokens, normalized: normalized, count: phones.count) {
                return .dial(contact, phones[index].sanitized)
            }
            if let byLabel = matchPhoneByLabel(tokens: tokens, normalized: normalized, phones: phones) {
                return .dial(contact, byLabel.sanitized)
            }
            let digits = normalized.filter { $0.isASCII && $0.isNumber }
            if digits.count >= 2 {
                let tailMatches = phones.filter { $0.sanitized.hasSuffix(digits) }
                if tailMatches.count == 1 {
                    return .dial(contact, tailMatches[0].sanitized)
                }
            }
            return .notUnderstood
        }
    }

    private static func pick(contact: DialContact) -> FollowupResolution {
        if contact.phones.count == 1 {
            return .dial(contact, contact.phones[0].sanitized)
        }
        return .needNumberChoice(contact, contact.phones)
    }

    private static func ordinalIndex(tokens: [String], normalized: String, count: Int) -> Int? {
        if normalized.contains("последн"), count > 0 {
            return count - 1
        }
        for token in tokens {
            for item in ordinalPrefixes where token.hasPrefix(item.prefix) {
                return item.index < count ? item.index : nil
            }
            if let idx = cardinalTokens[token] {
                return idx < count ? idx : nil
            }
        }
        return nil
    }

    private static func matchPhoneByLabel(tokens: [String], normalized: String, phones: [DialPhone]) -> DialPhone? {
        for pair in labelAliases where normalized.contains(pair.query) {
            let matched = phones.filter { phone in
                let label = PhoneMatcher.normalize(phone.label)
                return pair.labelMatches.contains { label.contains($0) }
            }
            if matched.count == 1 { return matched[0] }
        }
        let direct = phones.filter { phone in
            let labelTokens = PhoneMatcher.tokens(from: phone.label)
            return !labelTokens.isEmpty && tokens.contains { token in
                labelTokens.contains { !PhoneMatcher.stems(of: token).isDisjoint(with: PhoneMatcher.stems(of: $0)) }
            }
        }
        return direct.count == 1 ? direct[0] : nil
    }
}

enum CallPromptFormatter {
    static func prompt(for result: PhoneMatchResult, target: String) -> String {
        switch result {
        case .emptyTarget:
            return "Кому позвонить?"
        case .directNumber(let display, _):
            return "Звоню на номер \(display)."
        case .dial(let contact, _):
            return "Звоню: \(contact.displayName)."
        case .ambiguousContacts(let contacts):
            let names = contacts.prefix(3).map(\.displayName)
            if names.count == 2 {
                return "Нашла два контакта: \(names[0]) и \(names[1]). Кому позвонить?"
            }
            if contacts.count == 3 {
                return "Нашла три контакта: первый — \(names[0]), второй — \(names[1]), третий — \(names[2]). Кому позвонить?"
            }
            return "Нашла \(contacts.count) контактов, например \(names.joined(separator: ", ")). Уточните фамилию."
        case .ambiguousNumbers(let contact, let phones):
            let labels = describedPhones(phones)
            if labels.count == 2 {
                return "У контакта \(contact.displayName) два номера: \(labels[0]) и \(labels[1]). На какой позвонить?"
            }
            let prefix = labels.prefix(3).enumerated().map { idx, text in
                let word = ["первый", "второй", "третий"][idx]
                return "\(word) — \(text)"
            }.joined(separator: ", ")
            return "У контакта \(contact.displayName) \(phones.count) номера: \(prefix). На какой позвонить?"
        case .notFound:
            return target.isEmpty ? "Контакт не найден." : "Контакт «\(target)» не найден на часах."
        }
    }

    static func describedPhones(_ phones: [DialPhone]) -> [String] {
        let rawLabels = phones.map { $0.label.trimmingCharacters(in: .whitespacesAndNewlines) }
        var counts: [String: Int] = [:]
        for label in rawLabels where !label.isEmpty {
            counts[label.lowercased(), default: 0] += 1
        }
        return phones.map { phone in
            let trimmed = phone.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, counts[trimmed.lowercased(), default: 0] == 1 {
                return trimmed.lowercased()
            }
            let suffix = String(phone.sanitized.suffix(4))
            if suffix.count == 4 {
                return "номер на \(suffix)"
            }
            return "номер \(phone.sanitized)"
        }
    }
}

@MainActor
final class SystemPhoneCaller: PhoneCalling {
    private var openSystemURL: (@MainActor (URL) async -> Bool)?

    func setURLOpener(_ opener: (@MainActor (URL) async -> Bool)?) {
        openSystemURL = opener
    }

    func loadContacts() async -> ContactsLoadResult {
        let pref = UserDefaults.standard.object(forKey: WatchContext.contactsKey) as? Bool
        if pref == false {
            return .disabledInSettings
        }

        #if canImport(Contacts)
        var status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .notDetermined {
            let granted = (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
            status = CNContactStore.authorizationStatus(for: .contacts)
            if granted || WatchContext.isContactsAuthorizedStatus(status) {
                UserDefaults.standard.set(true, forKey: WatchContext.contactsKey)
            }
        }
        guard WatchContext.isContactsAuthorizedStatus(status) else {
            return .accessDenied
        }

        let loaded = await Task.detached(priority: .userInitiated) {
            Self.readContactsSnapshot()
        }.value
        return .authorized(loaded)
        #else
        return .accessDenied
        #endif
    }

    func dial(url: URL) async -> Bool {
        guard url.scheme?.lowercased() == "tel", let openSystemURL else { return false }
        return await openSystemURL(url)
    }

    #if canImport(Contacts)
    private nonisolated static func readContactsSnapshot() -> [DialContact] {
        let store = CNContactStore()
        let keys: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactMiddleNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactNicknameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        var contacts: [DialContact] = []
        try? store.enumerateContacts(with: request) { contact, _ in
            var seenSanitized: Set<String> = []
            var phones: [DialPhone] = []
            for item in contact.phoneNumbers {
                let raw = item.value.stringValue
                let sanitized = PhoneMatcher.sanitizePhone(raw)
                guard !sanitized.isEmpty, seenSanitized.insert(sanitized).inserted else { continue }
                let label = item.label.map { CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: $0) } ?? ""
                phones.append(DialPhone(label: label, number: raw, sanitized: sanitized))
            }
            guard !phones.isEmpty else { return }
            let full = [contact.givenName, contact.middleName, contact.familyName]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let display = [
                full,
                contact.nickname.trimmingCharacters(in: .whitespacesAndNewlines),
                contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines),
            ].first { !$0.isEmpty } ?? phones[0].number
            contacts.append(DialContact(
                id: contact.identifier,
                displayName: display,
                givenName: contact.givenName,
                middleName: contact.middleName,
                familyName: contact.familyName,
                nickname: contact.nickname,
                organizationName: contact.organizationName,
                phones: phones
            ))
        }
        return contacts
    }
    #endif
}
