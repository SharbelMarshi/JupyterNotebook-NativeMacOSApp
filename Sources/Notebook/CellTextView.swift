import AppKit
import SwiftUI

/// The text editor of a cell: code with syntax colours, or Markdown source in
/// which every paragraph takes the direction of its own text.
final class CellTextView: NSTextView {
    weak var cell: CellModel?
    weak var document: NotebookDocument?
    var language = "python"
    var showsLineNumbers = false
    var onTextChange: ((String) -> Void)?
    var onFocus: (() -> Void)?

    /// The suggestion drawn in grey after the cursor. Tab accepts it.
    private var ghostMatches: [String] = []
    private var ghostIndex = 0
    private var ghostLocation = -1
    private var completionStart = 0
    private var completionToken = 0
    private var completionTimer: Timer?
    /// The suggestions for the current place, before and after the kernel answered.
    private var localResult: CompletionEngine.Result?
    private var isDeleting = false
    private lazy var hint = SignatureHintPanel(view: self)
    private var inspectPopover: NSPopover?
    private var lastHighlighted: String?
    private var lastStyleKey = ""
    /// The font of plain text. `font` itself answers with whatever the first character has.
    private var editorFont: NSFont?
    /// Markdown takes its final look in the line where it is typed.
    private var livePreview = false
    private var cachedSpans: [LiveSpan] = []
    private var cachedSpansText: String?
    /// The elements the cursor is in: their Markdown characters are visible.
    private var revealed: [Int] = []
    private var revealCheckPending = false
    private var refitPending = false
    private var widestFormula: CGFloat = 0
    private var formulaLimit: CGFloat = 0
    private let lineSizer = FormulaLineSizer()
    /// Called with the height the text needs, whenever that height changes.
    var onHeightChange: ((CGFloat) -> Void)?
    private var lastReportedHeight: CGFloat = -1
    private var heightReportPending = false

    var isMarkdown: Bool { language == "markdown" }
    private var isCode: Bool { !isMarkdown && language != "text" }

    /// The space on the left for line numbers and breakpoints.
    private var gutter: CGFloat {
        guard isCode, showsLineNumbers || (document?.showDebugger ?? false) else { return 0 }
        return 34
    }

    static func make() -> CellTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 2
        layout.addTextContainer(container)
        let view = CellTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 24), textContainer: container)
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.textContainerInset = NSSize(width: 6, height: 7)
        // The height is set from outside (see CodeEditor), never by the view itself.
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = NSSize(width: 0, height: 0)
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.insertionPointColor = .labelColor
        layout.delegate = view.lineSizer
        return view
    }

    // MARK: Size

    /// The height the text needs at the current width.
    func fittingHeight() -> CGFloat {
        guard let container = textContainer, let layout = layoutManager else { return 24 }
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container).height
        let lineHeight = layout.defaultLineHeight(for: editorFont ?? font ?? NSFont.systemFont(ofSize: 13))
        return ceil(max(used, lineHeight) + textContainerInset.height * 2)
    }

    /// Report the needed height on the next turn of the run loop. Layout is
    /// never asked for while the text is being changed.
    func scheduleHeightReport() {
        guard onHeightChange != nil, !heightReportPending else { return }
        heightReportPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.heightReportPending = false
            let height = self.fittingHeight()
            if abs(height - self.lastReportedHeight) > 0.5 {
                self.lastReportedHeight = height
                self.onHeightChange?(height)
            }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged {
            scheduleHeightReport()
            if widestFormula > 0 { scheduleFormulaRefit() }
        }
    }

    override func didChangeText() {
        super.didChangeText()
        onTextChange?(string)
        highlight()
        scheduleHeightReport()
        scheduleAutomaticCompletion()
        if isPython { hint.update() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        highlight(force: true)
    }

    // MARK: Text and style

    func setText(_ text: String) {
        guard text != string else { return }
        let selected = selectedRange()
        string = text
        let length = (text as NSString).length
        setSelectedRange(NSRange(location: min(selected.location, length), length: 0))
        highlight(force: true)
        scheduleHeightReport()
    }

    func applyPendingSelection() {
        guard let cell, let range = cell.pendingSelection else { return }
        cell.pendingSelection = nil
        let length = (string as NSString).length
        guard range.location <= length else { return }
        let clamped = NSRange(location: range.location, length: min(range.length, length - range.location))
        window?.makeFirstResponder(self)
        setSelectedRange(clamped)
        scrollRangeToVisible(clamped)
        if clamped.length > 0 { showFindIndicator(for: clamped) }
    }

    func configure(language: String, font: NSFont, lineNumbers: Bool, livePreview: Bool = false) {
        let key = "\(language)|\(font.pointSize)|\(lineNumbers)|\(gutter)|\(livePreview)"
        self.language = language
        self.showsLineNumbers = lineNumbers
        self.livePreview = livePreview
        // Setting the font gives it to all of the text, so it is only set when it changes:
        // headings and bold keep theirs.
        if editorFont != font {
            editorFont = font
            self.font = font
            lastStyleKey = ""
        }
        if key != lastStyleKey {
            lastStyleKey = key
            highlight(force: true)
            scheduleHeightReport()
            needsDisplay = true
        }
    }

    func highlight(force: Bool = false) {
        guard let storage = textStorage else { return }
        let text = string
        if !force, text == lastHighlighted { return }
        lastHighlighted = text
        let full = NSRange(location: 0, length: storage.length)
        let baseFont = editorFont ?? font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let live = isLive

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        if isMarkdown {
            // Each paragraph follows its own text: Hebrew right to left, English left to right.
            paragraph.baseWritingDirection = .natural
            paragraph.alignment = .natural
        } else {
            paragraph.baseWritingDirection = .leftToRight
            paragraph.alignment = .left
            paragraph.firstLineHeadIndent = gutter
            paragraph.headIndent = gutter
        }

        storage.beginEditing()
        storage.setAttributes([.font: baseFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph],
                              range: full)
        if storage.length < 60_000, !live {
            let tokens = isMarkdown ? Highlighter.markdownTokens(text)
                : (language == "text" ? [] : Highlighter.tokens(code: text, language: language))
            let bold = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
            let italic = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
            // Formulas and code stay left to right inside right-to-left text.
            let leftToRight = [NSNumber(value: NSWritingDirection.leftToRight.rawValue
                                            | NSWritingDirectionFormatType.embedding.rawValue)]
            for token in tokens {
                let range = NSRange(location: token.location, length: token.length)
                guard NSMaxRange(range) <= storage.length else { continue }
                if let color = Palette.color(for: token.kind) {
                    storage.addAttribute(.foregroundColor, value: color, range: range)
                }
                switch token.kind {
                case .heading, .strong: storage.addAttribute(.font, value: bold, range: range)
                case .emphasis: storage.addAttribute(.font, value: italic, range: range)
                case .math, .code:
                    if isMarkdown { storage.addAttribute(.writingDirection, value: leftToRight, range: range) }
                case .string, .comment:
                    // Hebrew inside a string or a comment must not reorder the code around it.
                    storage.addAttribute(.writingDirection, value: leftToRight, range: range)
                default: break
                }
            }
        }
        if isMarkdown { applyLineDirections(to: storage, text: text) }
        if live {
            applyLivePreview(to: storage, text: text, baseFont: baseFont)
        } else {
            revealed = []
            widestFormula = 0
            lineSizer.isActive = false
        }
        storage.endEditing()
        typingAttributes = [.font: baseFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    }

    /// Give every line of Markdown source the direction of its own text.
    /// Formulas and code do not count: a Hebrew line that opens with `$x$` is
    /// still a Hebrew line.
    private func applyLineDirections(to storage: NSTextStorage, text: String) {
        let rightToLeft = NSMutableParagraphStyle()
        rightToLeft.lineSpacing = 2
        rightToLeft.baseWritingDirection = .rightToLeft
        rightToLeft.alignment = .right
        let leftToRight = NSMutableParagraphStyle()
        leftToRight.lineSpacing = 2
        leftToRight.baseWritingDirection = .leftToRight
        leftToRight.alignment = .left

        let ns = text as NSString
        var index = 0
        var inFence = false
        var inMath = false
        var previous = TextDirection.leftToRight
        while index < ns.length {
            let range = ns.lineRange(for: NSRange(location: index, length: 0))
            let line = ns.substring(with: range).trimmingCharacters(in: .newlines)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            var direction = TextDirection.leftToRight
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
            } else if inFence {
                direction = .leftToRight
            } else if trimmed.hasPrefix("$$") {
                if !trimmed.dropFirst(2).contains("$$") { inMath.toggle() }
            } else if inMath {
                if trimmed.hasSuffix("$$") { inMath = false }
            } else if trimmed.isEmpty {
                previous = .leftToRight
            } else {
                let own = TextDirection.detect(MarkdownInline.plainText(MarkdownInline.parse(line), forDirection: true))
                direction = own == .neutral ? previous : own
                previous = direction
            }
            storage.addAttribute(.paragraphStyle, value: direction == .rightToLeft ? rightToLeft : leftToRight, range: range)
            index = NSMaxRange(range)
        }
    }

    // MARK: Live preview of Markdown

    private var isLive: Bool {
        isMarkdown && livePreview && (textStorage?.length ?? 0) < 60_000
    }

    private func liveSpans(for text: String) -> [LiveSpan] {
        if cachedSpansText != text {
            cachedSpansText = text
            cachedSpans = LiveScanner.spans(text)
        }
        return cachedSpans
    }

    /// The elements the cursor is in or right next to. Their Markdown
    /// characters stay visible, so they can be edited.
    private func revealedSpans(_ spans: [LiveSpan]) -> [Int] {
        guard window?.firstResponder === self else { return [] }
        let selection = selectedRange()
        var result: [Int] = []
        for (index, span) in spans.enumerated() where !span.markers.isEmpty {
            if selection.location <= NSMaxRange(span.range), NSMaxRange(selection) >= span.range.location {
                result.append(index)
            }
        }
        return result
    }

    /// The width a formula may take before it is drawn smaller.
    private var formulaSpace: CGFloat {
        guard let container = textContainer else { return 400 }
        return max(container.size.width - 2 * container.lineFragmentPadding - 2 * LiveFormula.padding - 2, 60)
    }

    /// Give Markdown its final look in the line itself: headings large, bold
    /// bold, formulas drawn. The Markdown characters of an element only show
    /// while the cursor is in it.
    private func applyLivePreview(to storage: NSTextStorage, text: String, baseFont: NSFont) {
        let spans = liveSpans(for: text)
        revealed = revealedSpans(spans)
        let shown = Set(revealed)
        let ns = text as NSString
        let limit = formulaSpace
        formulaLimit = limit
        widestFormula = 0
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let leftToRight = [NSNumber(value: NSWritingDirection.leftToRight.rawValue
                                        | NSWritingDirectionFormatType.embedding.rawValue)]
        let headingScale: [CGFloat] = [1.9, 1.55, 1.3, 1.12, 1.0, 0.92]
        var markers: [(range: NSRange, visible: Bool)] = []
        var formulas: [(range: NSRange, formula: LiveFormula, display: Bool)] = []

        func set(_ key: NSAttributedString.Key, _ value: Any, _ range: NSRange) {
            if range.length > 0 { storage.addAttribute(key, value: value, range: range) }
        }

        for (index, span) in spans.enumerated() where NSMaxRange(span.range) <= storage.length {
            let visible = shown.contains(index)
            let content = span.content
            switch span.kind {
            case .heading(let level):
                let size = baseFont.pointSize * headingScale[min(max(level, 1), 6) - 1]
                set(.font, NSFont.systemFont(ofSize: size, weight: .semibold), span.range)
            case .strong:
                addTrait(.boldFontMask, to: storage, in: content)
            case .emphasis:
                addTrait(.italicFontMask, to: storage, in: content)
            case .strongEmphasis:
                addTrait(.boldFontMask, to: storage, in: content)
                addTrait(.italicFontMask, to: storage, in: content)
            case .strike:
                set(.strikethroughStyle, NSUnderlineStyle.single.rawValue, content)
            case .code:
                setMonospaced(storage, in: content, fallback: baseFont)
                set(.backgroundColor, LiveStyle.codeBackground, content)
                set(.writingDirection, leftToRight, span.range)
            case .link:
                set(.foregroundColor, NSColor.linkColor, content)
            case .math(let latex, let display):
                // Formulas stay left to right inside right-to-left text.
                set(.writingDirection, leftToRight, span.range)
                let size = (storage.attribute(.font, at: span.range.location, effectiveRange: nil) as? NSFont)?.pointSize
                    ?? baseFont.pointSize
                if !visible, span.range.length >= 3,
                   let formula = LiveFormula.make(latex: latex, display: display, fontSize: size, limit: limit, dark: dark) {
                    formulas.append((range: span.range, formula: formula, display: display))
                } else {
                    // Being edited, or not LaTeX that can be drawn: the source, in its colour.
                    set(.foregroundColor, Palette.math, span.range)
                }
                continue
            case .quote, .listMarker:
                set(.foregroundColor, NSColor.secondaryLabelColor, span.range)
            case .codeBlock:
                setMonospaced(storage, in: span.range, fallback: baseFont)
                set(.writingDirection, leftToRight, span.range)
            case .syntax:
                set(.foregroundColor, NSColor.tertiaryLabelColor, span.range)
            }
            for marker in span.markers {
                markers.append((range: marker, visible: visible))
            }
        }

        // Markers come last, so that nothing styled inside an element brings them back.
        for marker in markers where NSMaxRange(marker.range) <= storage.length {
            if marker.visible {
                set(.foregroundColor, NSColor.tertiaryLabelColor, marker.range)
            } else {
                storage.addAttributes(LiveStyle.hidden, range: marker.range)
            }
        }

        let centered = NSMutableParagraphStyle()
        centered.lineSpacing = 2
        centered.baseWritingDirection = .leftToRight
        centered.alignment = .center
        centered.paragraphSpacingBefore = 3
        centered.paragraphSpacing = 3
        let collapsed = NSMutableParagraphStyle()
        collapsed.baseWritingDirection = .leftToRight
        collapsed.alignment = .center

        for item in formulas {
            let range = item.range
            storage.addAttributes(LiveStyle.hidden, range: range)
            // The source takes no room any more. One of its characters is given
            // the width of the formula, and the formula is drawn there.
            var anchor = range.location
            if item.display, range.length >= 5, ownsItsLines(range, in: ns) {
                // A formula on lines of its own sits in the middle, on the line of its closing `$$`.
                anchor = NSMaxRange(range) - 2
                let block = ns.lineRange(for: range)
                let lastLine = ns.lineRange(for: NSRange(location: NSMaxRange(range) - 1, length: 0))
                if lastLine.location > block.location {
                    storage.addAttribute(.paragraphStyle, value: collapsed,
                                         range: NSRange(location: block.location, length: lastLine.location - block.location))
                }
                storage.addAttribute(.paragraphStyle, value: centered, range: lastLine)
            }
            let place = NSRange(location: anchor, length: 1)
            storage.addAttribute(.kern, value: item.formula.size.width + 2 * LiveFormula.padding, range: place)
            storage.addAttribute(.liveFormula, value: item.formula, range: place)
            widestFormula = max(widestFormula, item.formula.naturalWidth)
        }
        lineSizer.isActive = !formulas.isEmpty
    }

    private func addTrait(_ trait: NSFontTraitMask, to storage: NSTextStorage, in range: NSRange) {
        guard range.length > 0 else { return }
        var changes: [(font: NSFont, range: NSRange)] = []
        storage.enumerateAttribute(.font, in: range, options: []) { value, part, _ in
            guard let font = value as? NSFont else { return }
            changes.append((font: NSFontManager.shared.convert(font, toHaveTrait: trait), range: part))
        }
        for change in changes {
            storage.addAttribute(.font, value: change.font, range: change.range)
        }
    }

    private func setMonospaced(_ storage: NSTextStorage, in range: NSRange, fallback: NSFont) {
        guard range.length > 0 else { return }
        let size = (storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)?.pointSize
            ?? fallback.pointSize
        storage.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: size * 0.9, weight: .regular), range: range)
    }

    /// Whether nothing else is written on the lines of the formula.
    private func ownsItsLines(_ range: NSRange, in text: NSString) -> Bool {
        let lines = text.lineRange(for: range)
        let before = text.substring(with: NSRange(location: lines.location, length: range.location - lines.location))
        let after = text.substring(with: NSRange(location: NSMaxRange(range), length: NSMaxRange(lines) - NSMaxRange(range)))
        return before.allSatisfy { $0.isWhitespace } && after.allSatisfy { $0.isWhitespace }
    }

    /// When the cursor enters or leaves an element, show or hide its Markdown characters.
    private func scheduleRevealCheck() {
        guard isMarkdown, livePreview, !revealCheckPending else { return }
        revealCheckPending = true
        Task { @MainActor [weak self] in
            // Nothing moves under the mouse while it is still selecting.
            while NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            guard let self else { return }
            self.revealCheckPending = false
            guard self.isLive, !self.hasMarkedText() else { return }
            if self.revealedSpans(self.liveSpans(for: self.string)) != self.revealed {
                self.highlight(force: true)
                self.scheduleHeightReport()
                self.needsDisplay = true
            }
        }
    }

    /// A formula that was too wide for the cell is drawn again when the width changes.
    private func scheduleFormulaRefit() {
        guard !refitPending else { return }
        refitPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.refitPending = false
            let space = self.formulaSpace
            guard self.isLive, abs(space - self.formulaLimit) > 0.5,
                  self.widestFormula > min(space, self.formulaLimit) else { return }
            self.highlight(force: true)
            self.scheduleHeightReport()
            self.needsDisplay = true
        }
    }

    /// Draw every formula in the room its hidden source leaves free.
    private func drawFormulas(in dirtyRect: NSRect) {
        guard lineSizer.isActive, let layout = layoutManager, let storage = textStorage, storage.length > 0 else { return }
        let origin = textContainerOrigin
        storage.enumerateAttribute(.liveFormula, in: NSRange(location: 0, length: storage.length), options: []) { value, range, _ in
            guard let formula = value as? LiveFormula else { return }
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let place = layout.location(forGlyphAt: glyph)
            let rect = NSRect(x: origin.x + fragment.minX + place.x + LiveFormula.padding,
                              y: origin.y + fragment.minY + place.y + formula.descent - formula.size.height,
                              width: formula.size.width, height: formula.size.height)
            if rect.intersects(dirtyRect) {
                formula.image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                                   respectFlipped: true, hints: nil)
            }
        }
    }

    // MARK: Focus

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onFocus?()
            scheduleRevealCheck()
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        dismissCompletion()
        hint.hide()
        let resigned = super.resignFirstResponder()
        // Without the cursor, the whole cell shows its final look.
        if resigned { scheduleRevealCheck() }
        return resigned
    }

    // MARK: Keys

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers == "/" {
            toggleComment()
            return true
        }
        if flags == .command, event.keyCode == 36, let document {
            document.runSelected(advance: false)
            return true
        }
        if flags == [.command, .shift], event.charactersIgnoringModifiers == "-" || event.charactersIgnoringModifiers == "_",
           let document {
            document.splitActive()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let shift = flags.contains(.shift)
        let control = flags.contains(.control)
        let option = flags.contains(.option)
        let command = flags.contains(.command)
        let plain = !shift && !control && !option && !command
        let selection = selectedRange()
        let text = string as NSString

        if ghostSuffix != nil {
            switch event.keyCode {
            case 48 where plain: acceptGhost(); return
            case 53: dismissCompletion(); hint.dismiss(); return
            case 124 where command && !shift && !option && !control: acceptGhostWord(); return
            case 30 where option && !command && !control: cycleGhost(1); return
            case 33 where option && !command && !control: cycleGhost(-1); return
            default: break
            }
        }

        switch event.keyCode {
        case 36, 76:
            if let document {
                if shift { document.runSelected(advance: true); return }
                if control || command { document.runSelected(advance: false); return }
                if option { document.runSelected(advance: false, insertBelow: true); return }
            }
            if plain { insertNewlineKeepingIndent(); return }
        case 53:
            if hint.isVisible { hint.dismiss(); return }
            if let document {
                document.enterCommandMode()
                return
            }
        case 48:
            if shift {
                if selection.length > 0 { shiftLines(indent: false) } else if document != nil, isCode { requestInspect() }
                else { shiftLines(indent: false) }
                return
            }
            if selection.length > 0, text.substring(with: selection).contains("\n") {
                shiftLines(indent: true)
                return
            }
            if document != nil, isCode, selection.location > 0 {
                let before = text.character(at: selection.location - 1)
                let scalar = Unicode.Scalar(before)
                if let scalar, CharacterSet.alphanumerics.contains(scalar) || before == 46 || before == 95 {
                    requestCompletion(asked: true)
                    return
                }
            }
            insertText("    ", replacementRange: selection)
            return
        case 126 where plain && selection.length == 0 && document != nil:
            if text.lineRange(for: NSRange(location: selection.location, length: 0)).location == 0, let cell {
                document?.focusNeighbour(of: cell, delta: -1)
                return
            }
        case 125 where plain && selection.length == 0 && document != nil:
            let rest = NSRange(location: selection.location, length: text.length - selection.location)
            let lastLine = text.range(of: "\n", options: [], range: rest).location == NSNotFound
            if lastLine, let cell {
                document?.focusNeighbour(of: cell, delta: 1)
                return
            }
        case 51 where plain && selection.length == 0 && isCode:
            let line = text.lineRange(for: NSRange(location: selection.location, length: 0))
            let before = text.substring(with: NSRange(location: line.location, length: selection.location - line.location))
            if !before.isEmpty, before.allSatisfy({ $0 == " " }), before.count % 4 == 0 {
                insertText("", replacementRange: NSRange(location: selection.location - 4, length: 4))
                return
            }
        default:
            break
        }
        super.keyDown(with: event)
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        guard AppSettings.shared.autoCloseBrackets, isCode, let typed = insertString as? String, typed.count == 1,
              selectedRange().length == 0 else {
            super.insertText(insertString, replacementRange: replacementRange)
            return
        }
        let text = string as NSString
        let location = selectedRange().location
        let next: String = location < text.length ? text.substring(with: NSRange(location: location, length: 1)) : ""
        let pairs = ["(": ")", "[": "]", "{": "}"]
        if let close = pairs[typed], next.isEmpty || next == "\n" || next == " " || next == ")" || next == "]" || next == "}" {
            super.insertText(typed + close, replacementRange: replacementRange)
            setSelectedRange(NSRange(location: location + 1, length: 0))
            scheduleAutomaticCompletion()
            return
        }
        if [")", "]", "}"].contains(typed), next == typed {
            setSelectedRange(NSRange(location: location + 1, length: 0))
            return
        }
        super.insertText(insertString, replacementRange: replacementRange)
    }

    private func insertNewlineKeepingIndent() {
        let text = string as NSString
        let selection = selectedRange()
        let line = text.lineRange(for: NSRange(location: selection.location, length: 0))
        let head = text.substring(with: NSRange(location: line.location, length: selection.location - line.location))
        var indent = String(head.prefix(while: { $0 == " " || $0 == "\t" }))
        if isCode, head.trimmingCharacters(in: .whitespaces).hasSuffix(":") { indent += "    " }
        if isMarkdown {
            // Continue a list with the same marker.
            let trimmed = head.drop(while: { $0 == " " })
            if let marker = MarkdownParser.listMarker(head), trimmed.count > marker.content - marker.indent {
                if marker.ordered {
                    indent += "\(marker.number + 1). "
                } else {
                    indent += String(trimmed.prefix(1)) + " "
                }
            }
        }
        insertText("\n" + indent, replacementRange: selection)
    }

    private func selectedLineRange() -> NSRange {
        (string as NSString).lineRange(for: selectedRange())
    }

    private func shiftLines(indent: Bool) {
        let text = string as NSString
        let range = selectedLineRange()
        let lines = text.substring(with: range).components(separatedBy: "\n")
        var changed: [String] = []
        for (i, line) in lines.enumerated() {
            if i == lines.count - 1, line.isEmpty, lines.count > 1 { changed.append(line); continue }
            if indent {
                changed.append("    " + line)
            } else {
                var removed = 0
                var rest = Substring(line)
                while removed < 4, rest.hasPrefix(" ") { rest = rest.dropFirst(); removed += 1 }
                changed.append(String(rest))
            }
        }
        let replacement = changed.joined(separator: "\n")
        if shouldChangeText(in: range, replacementString: replacement) {
            replaceCharacters(in: range, with: replacement)
            didChangeText()
            setSelectedRange(NSRange(location: range.location, length: (replacement as NSString).length))
        }
    }

    private func toggleComment() {
        guard isCode else { return }
        let marker = LanguageSyntax.named(language).lineComments.first ?? "#"
        let text = string as NSString
        let range = selectedLineRange()
        var lines = text.substring(with: range).components(separatedBy: "\n")
        let trailingEmpty = lines.count > 1 && lines.last == ""
        if trailingEmpty { lines.removeLast() }
        let content = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let allCommented = !content.isEmpty && content.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix(marker) }
        let changed: [String] = lines.map { line in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
            let lead = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
            var body = String(line.dropFirst(lead.count))
            if allCommented {
                body = String(body.dropFirst(marker.count))
                if body.hasPrefix(" ") { body.removeFirst() }
            } else {
                body = marker + " " + body
            }
            return lead + body
        }
        let replacement = changed.joined(separator: "\n") + (trailingEmpty ? "\n" : "")
        if shouldChangeText(in: range, replacementString: replacement) {
            replaceCharacters(in: range, with: replacement)
            didChangeText()
            setSelectedRange(NSRange(location: range.location, length: (replacement as NSString).length))
        }
    }

    // MARK: Completion and help

    /// Kernels count the cursor in Unicode characters, text views in UTF-16 units.
    func scalarOffset(utf16 location: Int) -> Int {
        (string as NSString).substring(to: min(location, (string as NSString).length)).unicodeScalars.count
    }

    private func utf16Offset(scalars count: Int) -> Int {
        var offset = 0
        for (i, scalar) in string.unicodeScalars.enumerated() {
            if i >= count { break }
            offset += scalar.utf16.count
        }
        return offset
    }

    /// The part of the suggestion that is not typed yet, while it still fits the cursor.
    private var ghostSuffix: String? {
        guard ghostIndex < ghostMatches.count, window?.firstResponder === self else { return nil }
        let selection = selectedRange()
        let text = string as NSString
        guard selection.length == 0, selection.location == ghostLocation, completionStart <= selection.location,
              selection.location <= text.length else { return nil }
        let typed = text.substring(with: NSRange(location: completionStart, length: selection.location - completionStart))
        let match = ghostMatches[ghostIndex]
        guard match.count > typed.count, match.lowercased().hasPrefix(typed.lowercased()) else { return nil }
        return String(match.dropFirst(typed.count))
    }

    /// A suggestion is only drawn where it pushes nothing but closing brackets aside.
    private func lineAllowsGhost(at location: Int) -> Bool {
        let text = string as NSString
        guard location <= text.length else { return false }
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        let rest = text.substring(with: NSRange(location: location, length: NSMaxRange(line) - location))
        return rest.allSatisfy { " \t\n\r)]}:,\"'".contains($0) }
    }

    var isPython: Bool { isCode && language.lowercased().contains("python") }

    /// The code of the other cells, which completion reads for names.
    var otherCode: [String] {
        (document?.cells ?? []).filter { $0.kind == .code && $0 !== cell }.map(\.source)
    }

    /// Suggest something for the place of the cursor: at once what the app
    /// knows by itself, a moment later also what the kernel and the code
    /// analysis know.
    private func scheduleAutomaticCompletion() {
        completionTimer?.invalidate()
        completionToken += 1
        let deleting = isDeleting
        isDeleting = false
        let text = string as NSString
        let selection = selectedRange()
        guard AppSettings.shared.autoComplete, isCode, document != nil, window?.firstResponder === self, !deleting,
              !hasMarkedText(), selection.length == 0, selection.location > 0, selection.location <= text.length,
              lineAllowsGhost(at: selection.location) else {
            clearGhost()
            return
        }
        localResult = isPython ? CompletionEngine.suggest(code: string, cursor: selection.location, others: otherCode,
                                                          data: document?.dataHints ?? CompletionEngine.DataHints()) : nil
        if let result = localResult { show(result) } else { clearGhost() }

        // Names from outside: after a dot, or once two letters are typed.
        var start = selection.location
        while start > 0 {
            let unit = text.character(at: start - 1)
            let isWord = (unit >= 48 && unit <= 57) || (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122)
                || unit == 95 || unit == 46 || unit > 127
            if !isWord { break }
            start -= 1
        }
        let word = text.substring(with: NSRange(location: start, length: selection.location - start))
        let afterDot = word.hasSuffix(".") && word.count > 1
        let lastPart = word.split(separator: ".", omittingEmptySubsequences: false).last ?? ""
        guard word.first?.isNumber == false, afterDot || lastPart.count >= 2 else { return }
        // A column or a file inside quotes is found already.
        if localResult != nil, start > 0, [34, 39, 47].contains(text.character(at: start - 1)) { return }
        completionTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.requestCompletion(asked: false) }
        }
    }

    /// Put a list of suggestions behind the cursor; the one on screen stays when it is still in the list.
    private func show(_ result: CompletionEngine.Result) {
        let location = selectedRange().location
        let current = completionStart == result.start && ghostIndex < ghostMatches.count ? ghostMatches[ghostIndex] : nil
        // Keep it only while remote answers come in, or when typing goes along it.
        let typed = (string as NSString).substring(with: NSRange(location: result.start, length: location - result.start))
        ghostMatches = result.items
        ghostIndex = current.flatMap { $0.hasPrefix(typed) ? result.items.firstIndex(of: $0) : nil } ?? 0
        completionStart = result.start
        ghostLocation = location
        needsDisplay = true
    }

    override func deleteBackward(_ sender: Any?) {
        isDeleting = true
        super.deleteBackward(sender)
        isDeleting = false
    }

    private func clearGhost() {
        if !ghostMatches.isEmpty {
            ghostMatches = []
            needsDisplay = true
        }
        ghostIndex = 0
        ghostLocation = -1
    }

    private func dismissCompletion() {
        completionTimer?.invalidate()
        completionToken += 1
        clearGhost()
    }

    /// Ask the kernel, when it is free, and the code analysis.
    private func requestCompletion(asked: Bool) {
        guard let document else { return }
        let location = selectedRange().location
        completionToken += 1
        let token = completionToken
        if let kernel = document.kernel, kernel.status == .idle {
            let message = JupyterMessage.complete(code: string, cursor: scalarOffset(utf16: location),
                                                  session: kernel.clientSession)
            kernel.send(message) { [weak self] reply in
                guard let self, let start = reply.content["cursor_start"]?.intValue else { return }
                let names = (reply.content["matches"]?.arrayValue ?? []).compactMap { $0.stringValue }
                self.received(names, start: min(self.utf16Offset(scalars: start), location), certain: true,
                              asked: asked, token: token, location: location)
            }
        }
        guard isPython else { return }
        let index = cell.flatMap { document.index(of: $0.id) } ?? document.cells.count
        let before = document.cells[..<index].filter { $0.kind == .code }.map(\.source)
        let head = (string as NSString).substring(to: location).components(separatedBy: "\n")
        let code = string
        Task { [weak self] in
            guard let python = await document.analysisPython() else { return }
            guard let self, token == self.completionToken else { return }
            CodeAnalyzer.shared.complete(python: python, before: before, code: code, line: head.count,
                                         column: head.last?.unicodeScalars.count ?? 0,
                                         path: document.directory.appendingPathComponent("cell.py").path) { [weak self] answer in
                self?.received(answer.names, start: location - answer.length, certain: false,
                               asked: asked, token: token, location: location)
            }
        }
    }

    private func received(_ names: [String], start: Int, certain: Bool, asked: Bool, token: Int, location: Int) {
        guard token == completionToken, window?.firstResponder === self, !names.isEmpty, start >= 0, start <= location,
              selectedRange().location == location, selectedRange().length == 0 else { return }
        if asked, names.count == 1 {
            replaceTyped(from: start, with: names[0])
            return
        }
        guard lineAllowsGhost(at: location) else {
            // In the middle of a line there is no room for a suggestion: Tab completes as far as the names agree.
            clearGhost()
            let typed = (string as NSString).substring(with: NSRange(location: start, length: location - start))
            let candidates = names.filter { $0.count > typed.count && $0.hasPrefix(typed) }
            if asked, let first = candidates.first {
                let common = candidates.dropFirst().reduce(first) { $0.commonPrefix(with: $1) }
                if common.count > typed.count { replaceTyped(from: start, with: common) }
            }
            return
        }
        // Both answers are merged behind what the app found itself.
        localResult = CompletionEngine.merge(localResult, names: names, start: start, code: string, cursor: location,
                                             others: otherCode, certain: certain)
        if let result = localResult { show(result) } else { clearGhost() }
    }

    private func replaceTyped(from start: Int, with choice: String) {
        let location = selectedRange().location
        dismissCompletion()
        insertText(choice, replacementRange: NSRange(location: min(start, location), length: location - min(start, location)))
        // Inserting text asks for suggestions again; the accepted word needs none,
        // but `loss='` goes on with its value and `np.` with a name.
        if let last = choice.last, "='.(/".contains(last), !choice.hasSuffix("''"), !isClosedString(choice) { return }
        dismissCompletion()
    }

    private func isClosedString(_ text: String) -> Bool {
        text.last == "'" && text.filter { $0 == "'" }.count % 2 == 0
    }

    private func acceptGhost() {
        guard ghostSuffix != nil else { return }
        replaceTyped(from: completionStart, with: ghostMatches[ghostIndex])
    }

    /// Take only the next word of the suggestion; the rest stays on offer.
    private func acceptGhostWord() {
        guard let suffix = ghostSuffix else { return }
        let lead = suffix.prefix { !($0.isLetter || $0.isNumber || $0 == "_") }
        let word = suffix.dropFirst(lead.count).prefix { $0.isLetter || $0.isNumber || $0 == "_" }
        let part = String(lead) + String(word)
        let matches = ghostMatches
        let index = ghostIndex
        let start = completionStart
        insertText(part, replacementRange: selectedRange())
        if part.count < suffix.count {
            show(CompletionEngine.Result(start: start, items: [matches[index]] + matches.filter { $0 != matches[index] },
                                         isAttribute: false, nameStart: start))
            ghostIndex = 0
        }
    }

    /// Show the next or the previous name the kernel offered.
    private func cycleGhost(_ step: Int) {
        guard ghostMatches.count > 1 else { return }
        ghostIndex = (ghostIndex + step + ghostMatches.count) % ghostMatches.count
        needsDisplay = true
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if !stillSelecting {
            scheduleRevealCheck()
            if isPython { hint.update() }
        }
        guard !ghostMatches.isEmpty else { return }
        // Typing moves the cursor too; look again once the edit is complete.
        Task { @MainActor [weak self] in
            guard let self, !self.ghostMatches.isEmpty else { return }
            let selection = self.selectedRange()
            if selection.length != 0 || selection.location != self.ghostLocation { self.clearGhost() }
        }
    }

    /// Draw the suggestion in grey after the cursor, on the same line.
    private func drawGhost() {
        guard let suffix = ghostSuffix, let layout = layoutManager, let container = textContainer,
              let storage = textStorage else { return }
        let text = string as NSString
        let location = selectedRange().location
        guard location > 0, location <= text.length else { return }
        let baseFont = font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let glyph = layout.glyphIndexForCharacter(at: location - 1)
        let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let previous = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        let baseline = layout.location(forGlyphAt: glyph).y
        let origin = textContainerOrigin
        let x = origin.x + previous.maxX
        let y = origin.y + fragment.minY + baseline - baseFont.ascender
        let ghost = NSAttributedString(string: suffix, attributes: [.font: baseFont,
                                                                    .foregroundColor: NSColor.placeholderTextColor])
        // What follows the cursor on this line (closing brackets) moves behind the suggestion.
        var end = NSMaxRange(text.lineRange(for: NSRange(location: location, length: 0)))
        while end > location, text.character(at: end - 1) == 10 || text.character(at: end - 1) == 13 { end -= 1 }
        let restRange = NSRange(location: location, length: end - location)
        if restRange.length > 0 {
            let glyphs = layout.glyphRange(forCharacterRange: restRange, actualCharacterRange: nil)
            let restRect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            Palette.editorBackground.setFill()
            NSRect(x: x, y: origin.y + fragment.minY, width: max(restRect.maxX - previous.maxX, 0) + 2,
                   height: fragment.height).fill()
            let rest = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: restRange))
            rest.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: rest.length))
            ghost.draw(at: NSPoint(x: x, y: y))
            rest.draw(at: NSPoint(x: x + ghost.size().width, y: y))
        } else {
            ghost.draw(at: NSPoint(x: x, y: y))
        }
    }

    private func requestInspect() {
        guard let kernel = document?.kernel else { return }
        let location = selectedRange().location
        let message = JupyterMessage.inspect(code: string, cursor: scalarOffset(utf16: location),
                                             session: kernel.clientSession)
        kernel.send(message) { [weak self] reply in
            guard let self, reply.content["found"]?.boolValue == true,
                  let text = reply.content["data"]?["text/plain"]?.stringValue else { return }
            self.showInspect(ANSIParser.strip(text), at: location)
        }
    }

    private func showInspect(_ text: String, at location: Int) {
        inspectPopover?.close()
        guard let layout = layoutManager, let container = textContainer else { return }
        let label = NSTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 260))
        label.isEditable = false
        label.drawsBackground = false
        label.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        label.textColor = .labelColor
        label.string = text
        label.textContainerInset = NSSize(width: 8, height: 8)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 260))
        scroll.documentView = label
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        label.autoresizingMask = [.width]
        let controller = NSViewController()
        controller.view = scroll
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = NSSize(width: 520, height: 260)
        popover.behavior = .transient
        let glyph = layout.glyphIndexForCharacter(at: max(min(location, (string as NSString).length) - 1, 0))
        var rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        popover.show(relativeTo: rect, of: self, preferredEdge: .maxY)
        inspectPopover = popover
    }

    // MARK: Line numbers and breakpoints

    private func lineRects() -> [(line: Int, rect: NSRect)] {
        guard let layout = layoutManager, let container = textContainer else { return [] }
        layout.ensureLayout(for: container)
        let text = string as NSString
        var result: [(line: Int, rect: NSRect)] = []
        var index = 0
        var number = 1
        while index < text.length {
            let range = text.lineRange(for: NSRange(location: index, length: 0))
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            result.append((line: number, rect: layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)))
            index = NSMaxRange(range)
            number += 1
        }
        if text.length == 0 || text.character(at: text.length - 1) == 10 {
            var extra = layout.extraLineFragmentRect
            if extra.height == 0 {
                extra = NSRect(x: 0, y: result.last?.rect.maxY ?? 0, width: 10,
                               height: layout.defaultLineHeight(for: font ?? NSFont.systemFont(ofSize: 13)))
            }
            result.append((line: number, rect: extra))
        }
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        drawGutter()
        super.draw(dirtyRect)
        drawFormulas(in: dirtyRect)
        drawGhost()
    }

    private func drawGutter() {
        guard gutter > 0 else { return }
        let origin = textContainerOrigin
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: max((font?.pointSize ?? 13) - 2.5, 9), weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        for item in lineRects() {
            let y = origin.y + item.rect.minY
            if cell?.debugLine == item.line {
                Palette.currentLine.setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: item.rect.height).fill()
            }
            if cell?.breakpoints.contains(item.line) ?? false {
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: NSRect(x: origin.x + 1, y: y + (item.rect.height - 9) / 2, width: 9, height: 9)).fill()
            }
            if showsLineNumbers || (document?.showDebugger ?? false) {
                let label = "\(item.line)" as NSString
                let size = label.size(withAttributes: attributes)
                label.draw(at: NSPoint(x: origin.x + gutter - 6 - size.width, y: y + (item.rect.height - size.height) / 2),
                           withAttributes: attributes)
            }
        }
    }

    /// The line the cursor is on, counted from 1.
    var currentLine: Int {
        let text = string as NSString
        let location = min(selectedRange().location, text.length)
        return text.substring(to: location).components(separatedBy: "\n").count
    }

    override func mouseDown(with event: NSEvent) {
        dismissCompletion()
        let point = convert(event.locationInWindow, from: nil)
        if gutter > 0, point.x < textContainerOrigin.x + gutter - 4, let cell, document?.showDebugger ?? false {
            let y = point.y - textContainerOrigin.y
            if let hit = lineRects().first(where: { y >= $0.rect.minY && y < $0.rect.maxY }) {
                if cell.breakpoints.contains(hit.line) { cell.breakpoints.remove(hit.line) } else { cell.breakpoints.insert(hit.line) }
                needsDisplay = true
                return
            }
        }
        super.mouseDown(with: event)
    }
}

/// A cell editor inside SwiftUI. It is exactly as tall as its text: the text
/// view reports the height it needs and SwiftUI gives it that height.
struct CodeEditor: View {
    @ObservedObject var cell: CellModel
    var document: NotebookDocument?
    var language: String
    var font: NSFont
    var lineNumbers: Bool
    /// Changes when the debugger panel opens or closes, to redraw the gutter.
    var gutterKey = false
    /// Markdown takes its final look while it is typed.
    var livePreview = false
    @State private var height: CGFloat = 0

    private var estimate: CGFloat {
        let lines = cell.source.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        return ceil(CGFloat(lines) * (font.pointSize * 1.22 + 2)) + 14
    }

    var body: some View {
        CodeEditorRepresentable(cell: cell, document: document, language: language, font: font,
                                lineNumbers: lineNumbers, gutterKey: gutterKey, livePreview: livePreview,
                                height: $height)
            .frame(height: height > 0 ? height : estimate)
    }
}

struct CodeEditorRepresentable: NSViewRepresentable {
    @ObservedObject var cell: CellModel
    var document: NotebookDocument?
    var language: String
    var font: NSFont
    var lineNumbers: Bool
    var gutterKey: Bool
    var livePreview: Bool
    @Binding var height: CGFloat

    func makeNSView(context: Context) -> CellTextView {
        let view = CellTextView.make()
        view.cell = cell
        view.document = document
        view.string = cell.source
        view.configure(language: language, font: font, lineNumbers: lineNumbers, livePreview: livePreview)
        let model = cell
        weak var owner = document
        view.onTextChange = { text in
            if model.source != text {
                model.source = text
                owner?.markDirty()
            }
        }
        view.onFocus = { owner?.editorFocused(model) }
        let binding = $height
        view.onHeightChange = { value in
            if abs(binding.wrappedValue - value) > 0.5 { binding.wrappedValue = value }
        }
        cell.textView = view
        view.scheduleHeightReport()
        return view
    }

    func updateNSView(_ view: CellTextView, context: Context) {
        view.setText(cell.source)
        view.configure(language: language, font: font, lineNumbers: lineNumbers, livePreview: livePreview)
        view.needsDisplay = true
        if cell.textView !== view { cell.textView = view }
        if cell.wantsFocus || cell.pendingSelection != nil {
            cell.wantsFocus = false
            Task { @MainActor in
                guard let window = view.window else { return }
                if window.firstResponder !== view { window.makeFirstResponder(view) }
                view.applyPendingSelection()
            }
        }
    }
}
