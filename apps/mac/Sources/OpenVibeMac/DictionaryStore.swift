import Foundation

extension Notification.Name {
    static let openVibeDictionaryChanged = Notification.Name("openvibe.dictionary.changed")
}

struct AutoDictionaryTerm: Codable {
    let term: String
    var count: Int
}

final class DictionaryStore {
    static let shared = DictionaryStore()

    private enum Keys {
        static let manualTerms = "openvibe.dictionary.manualTerms"
        static let autoTerms = "openvibe.dictionary.autoTerms"
        static let blockedAutoTerms = "openvibe.dictionary.blockedAutoTerms"
    }

    private let defaults = UserDefaults.standard
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()
    private let commonChineseFragments: Set<String> = [
        "一个", "这个", "那个", "这些", "那些", "我们", "你们", "他们", "它们", "可以", "就是", "然后", "因为", "所以",
        "如果", "但是", "不是", "还是", "没有", "不要", "不会", "需要", "进行", "通过", "相关", "一些", "这种", "那种",
        "文字", "中文", "英文", "包含", "输入", "输出", "识别", "语音", "这个文字", "一个文字"
    ]
    private let commonChineseCharacters: Set<Character> = [
        "我", "你", "他", "她", "它", "们", "的", "了", "着", "过", "是", "在", "和", "与", "或", "就", "也", "都",
        "很", "还", "再", "又", "不", "没", "有", "要", "把", "被", "给", "让", "请", "帮", "说", "想", "用", "做"
    ]
    private let commonEnglishFragments: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "both", "but", "by", "can", "for", "from", "has", "have",
        "in", "into", "is", "it", "like", "not", "of", "on", "or", "our", "that", "the", "their", "this",
        "to", "well", "with", "you", "your", "text", "token", "tasks", "coding", "dense", "experts",
        "featuring", "generation", "mixture", "reasoning", "suited", "architectures"
    ]
    private let usefulChineseSuffixes = [
        "大学", "学院", "公司", "集团", "模型", "系统", "项目", "应用", "平台", "芯片", "算法", "框架", "数据库",
        "协议", "服务", "产品", "社区", "网站", "程序", "仓库", "论文", "基金", "实验室"
    ]

    var manualTerms: [String] {
        get { defaults.stringArray(forKey: Keys.manualTerms) ?? [] }
        set {
            defaults.set(normalized(newValue), forKey: Keys.manualTerms)
            notifyChanged()
        }
    }

    var autoTerms: [AutoDictionaryTerm] {
        guard let data = defaults.data(forKey: Keys.autoTerms),
              let terms = try? decoder.decode([AutoDictionaryTerm].self, from: data) else {
            return []
        }
        return normalizedAutoTerms(terms)
    }

    var promptTerms: [String] {
        Array((manualTerms + autoTerms.prefix(40).map(\.term)).prefix(80))
    }

    func deleteAutoTerm(_ term: String) {
        blockAutoTerm(term)
        let updated = autoTerms.filter { $0.term != term }
        saveAutoTerms(updated)
    }

    func renameAutoTerm(from oldTerm: String, to newTerm: String) {
        let normalizedTerm = newTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTerm.isEmpty else { return }

        var counts: [String: Int] = [:]
        for item in autoTerms {
            let key = item.term == oldTerm ? normalizedTerm : item.term
            counts[key, default: 1] = max(counts[key, default: 1], 1)
        }
        if oldTerm != normalizedTerm {
            blockAutoTerm(oldTerm)
        }

        let updated = counts
            .map { AutoDictionaryTerm(term: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count == rhs.count { return lhs.term < rhs.term }
                return lhs.count > rhs.count
            }
        saveAutoTerms(updated)
    }

    func updateManualTerms(from text: String) {
        manualTerms = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func learn(from text: String) {
        // Automatic dictionary entries come from explicit corrections, not frequency mining.
    }

    func rebuildAutoTerms(from texts: [String]) {
        // "Update" now cleans existing correction-based entries without mining history.
        saveAutoTerms(autoTerms)
    }

    func discardTermCandidate(_ term: String) {
        blockAutoTerm(term)
    }

    func learnCorrection(from rawTerm: String, to correctedTerm: String) {
        let raw = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        let corrected = correctedTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !corrected.isEmpty else { return }

        let candidates = correctionCandidates(from: corrected)
        guard !candidates.isEmpty else { return }

        var terms = autoTerms.filter { !candidates.contains($0.term) && $0.term != raw }
        for candidate in candidates {
            terms.append(AutoDictionaryTerm(term: candidate, count: 1))
        }
        saveAutoTerms(terms)
    }

    func pruneAutoTerms() {
        let pruned = autoTerms
        saveAutoTerms(pruned)
    }

    private func candidateTerms(from text: String) -> [String] {
        var terms = Set<String>()
        var cjkBuffer = ""
        var latinBuffer = ""

        func flushCJK() {
            terms.formUnion(chineseCandidates(from: cjkBuffer))
            cjkBuffer = ""
        }

        func flushLatin() {
            if latinBuffer.count >= 3 && latinBuffer.count <= 30 {
                terms.insert(latinBuffer)
            }
            latinBuffer = ""
        }

        for scalar in text.unicodeScalars {
            if isCJK(scalar) {
                flushLatin()
                cjkBuffer.append(Character(scalar))
            } else if isASCIILatinDigitConnector(scalar) {
                flushCJK()
                latinBuffer.append(Character(scalar))
            } else {
                flushCJK()
                flushLatin()
            }
        }
        flushCJK()
        flushLatin()
        return Array(terms)
    }

    private func correctionCandidates(from text: String) -> Set<String> {
        let trimmed = text.trimmingCharacters(in: correctionTrimSet)
        var candidates = Set<String>()

        if isUsefulAutoTerm(trimmed, count: 1), trimmed.contains(where: \.isWhitespace) {
            return [trimmed]
        }

        if isUsefulAutoTerm(trimmed, count: 1) {
            candidates.insert(trimmed)
        }

        for candidate in candidateTerms(from: trimmed) where isUsefulAutoTerm(candidate, count: 1) {
            candidates.insert(candidate)
        }

        for phrase in namedLatinPhrases(from: trimmed) where isUsefulAutoTerm(phrase, count: 1) {
            candidates.insert(phrase)
        }

        return candidates
    }

    private func namedLatinPhrases(from text: String) -> Set<String> {
        let pattern = #"[A-Z][A-Za-z0-9]*(?:[ _-]+[A-Z0-9][A-Za-z0-9]*)+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        let nsString = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsString.length))
        return Set(matches.map { nsString.substring(with: $0.range).trimmingCharacters(in: correctionTrimSet) })
    }

    private var correctionTrimSet: CharacterSet {
        var set = CharacterSet.whitespacesAndNewlines
        set.formUnion(.punctuationCharacters)
        set.insert(charactersIn: "，。！？；：「」『』（）【】《》、")
        return set
    }

    private func isUsefulAutoTerm(_ term: String, count: Int) -> Bool {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 30 else { return false }
        if commonChineseFragments.contains(trimmed) { return false }

        if containsLatin(trimmed) {
            return isUsefulLatinCandidate(trimmed, count: count)
        }

        if isAllCJK(trimmed) {
            return isUsefulChineseCandidate(trimmed, count: count)
        }

        return false
    }

    private func isUsefulLatinCandidate(_ term: String, count: Int) -> Bool {
        let lowercased = term.lowercased()
        guard term.count >= 3, term.count <= 30 else { return false }
        if commonEnglishFragments.contains(lowercased) { return false }

        let scalars = term.unicodeScalars
        let hasUppercase = scalars.contains { CharacterSet.uppercaseLetters.contains($0) }
        let hasDigit = scalars.contains { CharacterSet.decimalDigits.contains($0) }
        let hasConnector = term.contains("-") || term.contains("_")
        let isAllLowercaseLetters = scalars.allSatisfy { scalar in
            CharacterSet.lowercaseLetters.contains(scalar)
        }

        if hasUppercase || hasDigit || hasConnector {
            return true
        }

        return !isAllLowercaseLetters
    }

    private func isUsefulChineseCandidate(_ term: String, count: Int = 1) -> Bool {
        guard term.count >= 3, term.count <= 8 else { return false }
        if commonChineseFragments.contains(term) { return false }
        let characters = Array(term)
        if characters.filter({ commonChineseCharacters.contains($0) }).count >= max(2, term.count / 2) {
            return false
        }
        if term.contains(where: { String($0).rangeOfCharacter(from: .decimalDigits) != nil }) {
            return true
        }
        if usefulChineseSuffixes.contains(where: { term.hasSuffix($0) }) {
            return true
        }
        return true
    }

    private func chineseCandidates(from text: String) -> Set<String> {
        let characters = Array(text)
        guard characters.count >= 3 else { return [] }

        var terms = Set<String>()
        if isUsefulChineseCandidate(text) {
            terms.insert(text)
        }

        for start in characters.indices {
            let maximumLength = min(8, characters.count - start)
            guard maximumLength >= 3 else { continue }
            for length in 3...maximumLength {
                let candidate = String(characters[start..<(start + length)])
                if isUsefulChineseCandidate(candidate) {
                    terms.insert(candidate)
                }
            }
        }
        return terms
    }

    private func containsLatin(_ term: String) -> Bool {
        term.unicodeScalars.contains { CharacterSet.letters.contains($0) && !isCJK($0) }
    }

    private func isAllCJK(_ term: String) -> Bool {
        !term.isEmpty && term.unicodeScalars.allSatisfy(isCJK)
    }

    private func isCJK(_ scalar: UnicodeScalar) -> Bool {
        (0x4E00...0x9FFF).contains(Int(scalar.value))
    }

    private func isASCIILatinDigitConnector(_ scalar: UnicodeScalar) -> Bool {
        (48...57).contains(Int(scalar.value))
            || (65...90).contains(Int(scalar.value))
            || (97...122).contains(Int(scalar.value))
            || scalar == "-"
            || scalar == "_"
    }

    private func normalized(_ terms: [String]) -> [String] {
        Array(Set(terms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
    }

    private var blockedAutoTerms: Set<String> {
        get {
            Set(defaults.stringArray(forKey: Keys.blockedAutoTerms) ?? [])
        }
        set {
            defaults.set(Array(newValue).sorted(), forKey: Keys.blockedAutoTerms)
        }
    }

    private func canonicalAutoTerm(_ term: String) -> String? {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if blockedAutoTerms.contains(trimmed) {
            return nil
        }
        return trimmed
    }

    private func blockAutoTerm(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var blocked = blockedAutoTerms
        blocked.insert(trimmed)
        blockedAutoTerms = blocked
    }

    private func saveAutoTerms(_ terms: [AutoDictionaryTerm]) {
        let sorted = normalizedAutoTerms(terms)
        if let data = try? encoder.encode(Array(sorted.prefix(120))) {
            defaults.set(data, forKey: Keys.autoTerms)
            notifyChanged()
        }
    }

    private func normalizedAutoTerms(_ terms: [AutoDictionaryTerm]) -> [AutoDictionaryTerm] {
        var counts: [String: Int] = [:]
        for term in terms {
            guard let canonicalTerm = canonicalAutoTerm(term.term),
                  isUsefulAutoTerm(canonicalTerm, count: term.count) else {
                continue
            }
            counts[canonicalTerm, default: 1] = max(counts[canonicalTerm, default: 1], 1)
        }

        return counts
            .map { AutoDictionaryTerm(term: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                lhs.term.localizedStandardCompare(rhs.term) == .orderedAscending
            }
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: .openVibeDictionaryChanged, object: self)
    }
}
