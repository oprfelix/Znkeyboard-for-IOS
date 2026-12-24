/// What a text field lets a keyboard do with the text being composed.
public protocol MarkableField: AnyObject {
    func markInField(_ text: String)
    func unmarkField()
    func insertInField(_ text: String)
}

/// Writes a composition into a field whose changes take effect late and out of order.
///
/// iOS settles unmarked text late: a mark inserted right after a word landed before it (「ni」 then
/// ？ gave ？你), and new marked text took the word's place (yanju, pick 盐: only ju was left). So
/// words picked while letters remain stay marked, in front of those letters, and everything is
/// settled once, at the end of the turn of the run loop that finishes the composition.
public final class MarkedTextWriter {
    private weak var field: MarkableField?
    private let later: (@escaping () -> Void) -> Void
    private var hasMarkedText = false
    /// Finished text, marked until the end of this turn.
    private var settling: String?
    /// Words already picked, marked in front of the letters still being composed.
    private var picked = ""
    private var sawText = false

    /// [later] runs its argument at the end of this turn of the run loop.
    public init(field: MarkableField, later: @escaping (@escaping () -> Void) -> Void) {
        self.field = field
        self.later = later
    }

    /// Shows [text] as what is being composed; empty takes it back out.
    public func compose(_ text: String) {
        if let settling {
            // The same turn goes on composing: what was picked waits with it.
            picked = settling
            self.settling = nil
        }
        if !text.isEmpty {
            field?.markInField(picked + text)
            hasMarkedText = true
        } else if !picked.isEmpty {
            // The letters are gone; the words picked before them stay.
            finish(with: "")
        } else {
            if hasMarkedText {
                field?.markInField("")
                field?.unmarkField()
            }
            hasMarkedText = false
        }
    }

    /// [text] is picked for the first letters; the rest show with the next [compose], which on the
    /// 9-key keyboard comes only once their pinyin is worked out.
    public func pick(_ text: String) {
        picked = (settling ?? picked) + text
        settling = nil
        hasMarkedText = true
        field?.markInField(picked)
    }

    public func commit(_ text: String) {
        if let settling {
            self.settling = settling + text
            field?.markInField(settling + text)
        } else if hasMarkedText {
            finish(with: text)
        } else {
            field?.insertInField(text)
        }
    }

    /// Settles finished text now, as before something else touches the field.
    public func settle() {
        guard settling != nil else { return }
        settling = nil
        field?.unmarkField()
    }

    /// The keyboard is leaving the field: words already picked stay in it.
    public func leave() {
        if !picked.isEmpty { finish(with: "") }
        settle()
        hasMarkedText = false
    }

    /// An app that empties the field, as after sending, takes the picked words with it. Only a
    /// field seen with text can be emptied: some never report what they hold.
    public func fieldChanged(isEmpty: Bool) {
        if !isEmpty {
            sawText = !picked.isEmpty
        } else if sawText {
            sawText = false
            picked = ""
        }
    }

    private func finish(with text: String) {
        let whole = picked + text
        picked = ""
        hasMarkedText = false
        settling = whole
        field?.markInField(whole)
        later { [weak self] in self?.settle() }
    }
}
