import AppKit
import Foundation

final class CorrectionObserver {
    private let inserter: TextInserter
    private var timer: Timer?
    private var session: CorrectionSession?
    private var eventMonitors: [Any] = []
    private var correctionDebounceTask: DispatchWorkItem?
    private var pendingCorrections: [(raw: String, corrected: String)] = []
    private var lastDetectedText: String?

    init(inserter: TextInserter) {
        self.inserter = inserter
    }

    func observe(insertedText: String, target: TextInsertionTarget?) {
        correctionDebounceTask?.cancel()
        correctionDebounceTask = nil
        pendingCorrections.removeAll()
        lastDetectedText = nil
        timer?.invalidate()
        timer = nil
        session = nil

        let rawText = insertedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard rawText.count >= 3 else { return }

        beginObservation(rawText: rawText, target: target, attempt: 0)
    }

    func stop() {
        correctionDebounceTask?.cancel()
        correctionDebounceTask = nil
        pendingCorrections.removeAll()
        lastDetectedText = nil
        timer?.invalidate()
        timer = nil
        session = nil
        for monitor in eventMonitors {
            NSEvent.removeMonitor(monitor)
        }
        eventMonitors.removeAll()
    }

    private func poll(target: TextInsertionTarget?) {
        guard let session else { return }
        if Date().timeIntervalSince(session.startedAt) > 60 {
            stop()
            return
        }

        guard let snapshot = inserter.snapshot(for: target),
              let editedText = extractEditedText(from: snapshot.value, session: session) else {
            return
        }

        let cleanedEditedText = editedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanedEditedText != session.rawText else {
            pendingCorrections.removeAll()
            lastDetectedText = nil
            return
        }

        // Don't restart debounce if the text hasn't changed since last detection.
        // This prevents the 1s polling timer from indefinitely resetting the debounce.
        guard cleanedEditedText != lastDetectedText else { return }
        lastDetectedText = cleanedEditedText

        let corrections = extractCorrections(from: session.rawText, to: cleanedEditedText)
        guard !corrections.isEmpty else {
            pendingCorrections.removeAll()
            return
        }

        pendingCorrections = corrections

        correctionDebounceTask?.cancel()
        let capturedTarget = target
        let task = DispatchWorkItem { [weak self] in
            guard let self, !self.pendingCorrections.isEmpty else { return }
            self.timer?.invalidate()
            self.timer = nil

            // Update history with the user's final edited text
            if let session = self.session,
               let snapshot = self.inserter.snapshot(for: capturedTarget),
               let editedText = self.extractEditedText(from: snapshot.value, session: session) {
                let cleaned = editedText.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned != session.rawText {
                    HistoryStore.shared.updateLatest(text: cleaned)
                }
            }

            self.promptForCorrectionCommit(self.pendingCorrections)
        }
        correctionDebounceTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: task)
    }

    private func beginObservation(rawText: String, target: TextInsertionTarget?, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }

            if let snapshot = self.inserter.snapshot(for: target),
               let insertedRange = self.findInsertedRange(rawText, in: snapshot) {
                self.session = CorrectionSession(
                    rawText: rawText,
                    prefixAnchor: self.anchorBefore(range: insertedRange, in: snapshot.value),
                    suffixAnchor: self.anchorAfter(range: insertedRange, in: snapshot.value),
                    startedAt: Date()
                )
                self.timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    self?.poll(target: target)
                }
                self.startEventMonitors(target: target)
                return
            }

            if attempt < 12 {
                self.beginObservation(rawText: rawText, target: target, attempt: attempt + 1)
            }
        }
    }

    private func findInsertedRange(_ insertedText: String, in snapshot: TextSnapshot) -> NSRange? {
        let value = snapshot.value as NSString
        let inserted = insertedText as NSString
        let cursor = max(0, min(snapshot.selectedRange.location, value.length))

        if cursor >= inserted.length {
            let rangeBeforeCursor = NSRange(location: cursor - inserted.length, length: inserted.length)
            if value.substring(with: rangeBeforeCursor) == insertedText {
                return rangeBeforeCursor
            }
        }

        let searchRange = NSRange(location: 0, length: value.length)
        let found = value.range(of: insertedText, options: [.backwards], range: searchRange)
        return found.location == NSNotFound ? nil : found
    }

    private func anchorBefore(range: NSRange, in value: String) -> String {
        let nsString = value as NSString
        let length = min(24, range.location)
        guard length > 0 else { return "" }
        return nsString.substring(with: NSRange(location: range.location - length, length: length))
    }

    private func anchorAfter(range: NSRange, in value: String) -> String {
        let nsString = value as NSString
        let start = range.location + range.length
        let length = min(24, max(0, nsString.length - start))
        guard length > 0 else { return "" }
        return nsString.substring(with: NSRange(location: start, length: length))
    }

    private func extractEditedText(from value: String, session: CorrectionSession) -> String? {
        let nsString = value as NSString
        var start = 0
        var end = nsString.length

        if !session.prefixAnchor.isEmpty {
            let prefixRange = nsString.range(of: session.prefixAnchor)
            guard prefixRange.location != NSNotFound else { return nil }
            start = prefixRange.location + prefixRange.length
        }

        if !session.suffixAnchor.isEmpty {
            let suffixSearchRange = NSRange(location: start, length: max(0, nsString.length - start))
            let suffixRange = nsString.range(of: session.suffixAnchor, options: [], range: suffixSearchRange)
            guard suffixRange.location != NSNotFound else { return nil }
            end = suffixRange.location
        }

        guard end >= start else { return nil }
        let length = end - start
        guard length <= max((session.rawText as NSString).length * 3, 120) else { return nil }
        return nsString.substring(with: NSRange(location: start, length: length))
    }

    private func startEventMonitors(target: TextInsertionTarget?) {
        for monitor in eventMonitors {
            NSEvent.removeMonitor(monitor)
        }
        eventMonitors.removeAll()

        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseUp, .rightMouseUp]
        let globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self?.poll(target: target)
            }
        }
        let localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                self?.poll(target: target)
            }
            return event
        }

        if let globalMonitor { eventMonitors.append(globalMonitor) }
        if let localMonitor { eventMonitors.append(localMonitor) }
    }

    private func extractCorrections(from rawText: String, to editedText: String) -> [(raw: String, corrected: String)] {
        let rawTokens = correctionTokens(rawText)
        let editedTokens = correctionTokens(editedText)
        guard !rawTokens.isEmpty, !editedTokens.isEmpty else { return [] }

        let rawCount = rawTokens.count
        let editedCount = editedTokens.count
        var dp = Array(repeating: Array(repeating: 0, count: editedCount + 1), count: rawCount + 1)

        for i in stride(from: rawCount - 1, through: 0, by: -1) {
            for j in stride(from: editedCount - 1, through: 0, by: -1) {
                if rawTokens[i] == editedTokens[j] {
                    dp[i][j] = dp[i + 1][j + 1] + 1
                } else {
                    dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }

        var corrections: [(raw: String, corrected: String)] = []
        var rawChanged: [String] = []
        var editedChanged: [String] = []
        var i = 0
        var j = 0

        func flush() {
            let raw = rawChanged.joined().trimmingCharacters(in: correctionTrimSet)
            let corrected = editedChanged.joined().trimmingCharacters(in: correctionTrimSet)
            if isPlausibleCorrection(raw: raw, corrected: corrected) {
                corrections.append((raw, corrected))
            }
            rawChanged.removeAll()
            editedChanged.removeAll()
        }

        while i < rawCount || j < editedCount {
            if i < rawCount, j < editedCount, rawTokens[i] == editedTokens[j] {
                flush()
                i += 1
                j += 1
            } else if j >= editedCount || (i < rawCount && dp[i + 1][j] >= dp[i][j + 1]) {
                rawChanged.append(rawTokens[i])
                i += 1
            } else {
                editedChanged.append(editedTokens[j])
                j += 1
            }
        }
        flush()

        return corrections
    }

    private func promptForCorrectionCommit(_ corrections: [(raw: String, corrected: String)]) {
        let maxEditable = 5
        let visibleCount = min(corrections.count, maxEditable)
        let fieldWidth: CGFloat = 220

        var rawFields: [NSTextField] = []
        var correctedFields: [NSTextField] = []

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 0, bottom: 0, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let instructions = NSTextField(labelWithString: "可编辑旧词和新词后提交：")
        stack.addArrangedSubview(instructions)

        for i in 0..<visibleCount {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 8
            row.alignment = .centerY

            let oldField = NSTextField()
            oldField.stringValue = corrections[i].raw
            oldField.bezelStyle = .roundedBezel
            oldField.placeholderString = "旧词"
            oldField.translatesAutoresizingMaskIntoConstraints = false
            oldField.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

            let arrow = NSTextField(labelWithString: "→")
            arrow.alignment = .center

            let newField = NSTextField()
            newField.stringValue = corrections[i].corrected
            newField.bezelStyle = .roundedBezel
            newField.placeholderString = "新词"
            newField.translatesAutoresizingMaskIntoConstraints = false
            newField.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true

            rawFields.append(oldField)
            correctedFields.append(newField)

            row.addArrangedSubview(oldField)
            row.addArrangedSubview(arrow)
            row.addArrangedSubview(newField)
            stack.addArrangedSubview(row)
        }

        if corrections.count > maxEditable {
            let extra = NSTextField(labelWithString: "以及其他 \(corrections.count - maxEditable) 项修正")
            extra.textColor = .secondaryLabelColor
            stack.addArrangedSubview(extra)
        }

        // Size the wrapper to the stack's actual content height
        let accessoryWidth: CGFloat = fieldWidth * 2 + 80
        stack.widthAnchor.constraint(equalToConstant: accessoryWidth).isActive = true
        stack.needsLayout = true
        stack.layoutSubtreeIfNeeded()
        let requiredHeight = stack.fittingSize.height
        let accessoryView = NSView(frame: NSRect(x: 0, y: 0, width: accessoryWidth, height: requiredHeight))
        accessoryView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: accessoryView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: accessoryView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: accessoryView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: accessoryView.bottomAnchor),
        ])

        let alert = NSAlert()
        alert.messageText = "自动词典"
        alert.accessoryView = accessoryView
        alert.addButton(withTitle: "提交")
        alert.addButton(withTitle: "撤销并忽略")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            for i in 0..<corrections.count {
                let raw = i < visibleCount
                    ? rawFields[i].stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    : corrections[i].raw
                let corrected = i < visibleCount
                    ? correctedFields[i].stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    : corrections[i].corrected
                guard !raw.isEmpty, !corrected.isEmpty else { continue }
                DictionaryStore.shared.learnCorrection(from: raw, to: corrected)
            }
        case .alertSecondButtonReturn:
            for correction in corrections {
                DictionaryStore.shared.discardTermCandidate(correction.corrected)
            }
        default:
            break
        }

        stop()
    }

    private var correctionTrimSet: CharacterSet {
        var set = CharacterSet.whitespacesAndNewlines
        set.formUnion(.punctuationCharacters)
        set.insert(charactersIn: "，。！？；：「」『』（）【】《》、")
        return set
    }

    private func isPlausibleCorrection(raw: String, corrected: String) -> Bool {
        guard raw != corrected,
              raw.count >= 2,
              corrected.count >= 2,
              raw.count <= 30,
              corrected.count <= 30 else {
            return false
        }

        if raw.contains(" ") && !looksLikeNamedTerm(raw) {
            return false
        }
        if corrected.contains(" ") && !looksLikeNamedTerm(corrected) {
            return false
        }
        if isNumericOnlyCorrection(raw: raw, corrected: corrected) {
            return false
        }

        let rawScalars = raw.unicodeScalars
        let correctedScalars = corrected.unicodeScalars
        let correctedHasSignal = correctedScalars.contains { scalar in
            CharacterSet.uppercaseLetters.contains(scalar)
                || CharacterSet.decimalDigits.contains(scalar)
                || isCJK(scalar)
        }
        let rawHasSignal = rawScalars.contains { scalar in
            CharacterSet.letters.contains(scalar)
                || CharacterSet.decimalDigits.contains(scalar)
                || isCJK(scalar)
        }

        return rawHasSignal && correctedHasSignal
    }

    private func isNumericOnlyCorrection(raw: String, corrected: String) -> Bool {
        let chineseNumerals = Set("零一二三四五六七八九十百千万亿两点")
        let rawIsChineseNumber = !raw.isEmpty && raw.allSatisfy { chineseNumerals.contains($0) }
        let correctedIsArabicNumber = !corrected.isEmpty && corrected.unicodeScalars.allSatisfy {
            CharacterSet.decimalDigits.contains($0) || $0 == "." || $0 == ","
        }
        return rawIsChineseNumber && correctedIsArabicNumber
    }

    private func looksLikeNamedTerm(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 30 else { return false }

        let parts = trimmed
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard parts.count <= 5 else { return false }

        let scalars = trimmed.unicodeScalars
        let hasUppercase = scalars.contains { CharacterSet.uppercaseLetters.contains($0) }
        let hasDigit = scalars.contains { CharacterSet.decimalDigits.contains($0) }
        let hasCJK = scalars.contains { isCJK($0) }
        let hasLetter = scalars.contains { CharacterSet.letters.contains($0) }

        return hasLetter && (hasUppercase || hasDigit || hasCJK)
    }

    private func correctionTokens(_ text: String) -> [String] {
        let characters = Array(text)
        var rawTokens: [String] = []
        var index = 0

        while index < characters.count {
            let character = characters[index]
            if isLatinDigitConnector(character) {
                var token = ""
                while index < characters.count, isLatinDigitConnector(characters[index]) {
                    token.append(characters[index])
                    index += 1
                }
                rawTokens.append(token)
            } else {
                rawTokens.append(String(character))
                index += 1
            }
        }

        return mergeNamedLatinPhrases(rawTokens)
    }

    private func mergeNamedLatinPhrases(_ tokens: [String]) -> [String] {
        var merged: [String] = []
        var index = 0

        while index < tokens.count {
            guard isLatinDigitToken(tokens[index]) else {
                merged.append(tokens[index])
                index += 1
                continue
            }

            var phrase = tokens[index]
            var partCount = 1
            var cursor = index + 1

            while cursor + 1 < tokens.count,
                  tokens[cursor].allSatisfy({ $0.isWhitespace }),
                  isLatinDigitToken(tokens[cursor + 1]) {
                phrase += tokens[cursor] + tokens[cursor + 1]
                partCount += 1
                cursor += 2
            }

            if partCount > 1, looksLikeNamedTerm(phrase) {
                merged.append(phrase)
                index = cursor
            } else {
                merged.append(tokens[index])
                index += 1
            }
        }

        return merged
    }

    private func isLatinDigitToken(_ token: String) -> Bool {
        !token.isEmpty && token.allSatisfy(isLatinDigitConnector)
    }

    private func isLatinDigitConnector(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else {
            return false
        }
        return (48...57).contains(Int(scalar.value))
            || (65...90).contains(Int(scalar.value))
            || (97...122).contains(Int(scalar.value))
            || scalar == "-"
            || scalar == "_"
    }

    private func isCJK(_ scalar: UnicodeScalar) -> Bool {
        (0x4E00...0x9FFF).contains(Int(scalar.value))
    }
}

private struct CorrectionSession {
    let rawText: String
    let prefixAnchor: String
    let suffixAnchor: String
    let startedAt: Date
}
