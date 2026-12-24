/// How a translation to send should sound. What the user receives is always translated faithfully.
public enum TranslateStyle: String, CaseIterable, Sendable {
    /// As the text itself sounds: nothing is added to the prompt.
    case auto, casual, business, polite, concise

    public var chineseName: String {
        switch self {
        case .auto: return "自动"
        case .casual: return "日常"
        case .business: return "商务"
        case .polite: return "礼貌"
        case .concise: return "简洁"
        }
    }

    private var instruction: String? {
        switch self {
        case .auto: return nil
        case .casual: return "Casual. Write the way a native speaker texts a friend or family member: relaxed, warm, everyday words, contractions where the language has them. No business phrases or stiff courtesy, and no slang the user's text does not suggest."
        case .business: return "Business. Write the way an experienced professional writes to a client or partner: clear, courteous, correct terms, complete sentences. Not stiff, wordy, or old-fashioned."
        case .polite: return "Polite. Be considerate and tactful, softening requests, refusals, and apologies the way a courteous native speaker would, with the language's polite forms where it has them. Not servile or long-winded."
        case .concise: return "Concise. Say it in as few words as sound natural: short, direct sentences, without filler or pleasantries. Keep every fact, number, question, and request."
        }
    }

    /// What follows the translate prompt, which otherwise keeps the text's own tone.
    var prompt: String {
        guard let instruction else { return "" }
        return """


        ---

        Style chosen by the user: \(instruction)

        This overrides any earlier instruction to keep the tone or level of formality, or to change as little as possible. It changes only how the text sounds: keep the meaning and intent, and do not add facts, promises, greetings, or sign-offs that are not in the user's text.
        """
    }
}
