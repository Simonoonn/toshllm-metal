import Foundation

/// Appending a describe-a-picture clause to the prompt, once.
///
/// The reference rows already know what is in each `<Picture N>`; clicking one
/// should write that sentence into the prompt instead of asking the user to
/// retype it. Kept out of the view so the separator rules can be tested.
enum PromptInsert {
    /// `<Picture N>: <caption>`, joined to whatever is already there.
    /// Returns the prompt unchanged when that caption is already in it, so a
    /// second click on the same row does not duplicate the sentence.
    static func caption(_ caption: String, picture: Int, into prompt: String) -> String {
        let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return prompt }
        guard !prompt.contains(text) else { return prompt }
        let chunk = "<Picture \(picture)>：\(text)"
        let current = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return chunk }
        // Chinese prompts read as one sentence: a comma unless the previous
        // clause already ended, a space after Latin punctuation.
        let tail = prompt.trimmingCharacters(in: .whitespacesAndNewlines).last
        let closed = tail.map { "。！？，、；：.!?,;:\n".contains($0) } ?? true
        return prompt + (closed ? " " : "，") + chunk
    }

    /// The bare token, for the badge row: `<Picture N>`.
    static func token(_ picture: Int) -> String { "<Picture \(picture)>" }
}
