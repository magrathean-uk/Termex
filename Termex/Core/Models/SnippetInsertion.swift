import SwiftData

/// Stores a new snippet or a copy of one with an order value that puts it where the user expects it. If the
/// order cannot be read or the change cannot be saved, nothing is stored and the error goes to the caller.
enum SnippetInsertion {
    /// Puts the snippet after all others and saves it.
    static func add(
        _ snippet: Snippet,
        in context: ModelContext,
        fetch: (ModelContext) throws -> [Snippet] = { try $0.fetch(FetchDescriptor<Snippet>()) },
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        do {
            let snippets = try fetch(context)
            if snippets.contains(where: { $0.sortOrder == .max }) {
                closeGaps(in: snippets)
            }
            snippet.sortOrder = (snippets.lazy.map(\.sortOrder).max() ?? -1) + 1
            context.insert(snippet)
            try save(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Puts a copy one place after the original and saves it.
    static func duplicate(
        _ snippet: Snippet,
        in context: ModelContext,
        fetch: (ModelContext) throws -> [Snippet] = { try $0.fetch(FetchDescriptor<Snippet>()) },
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        do {
            if snippet.sortOrder == .max {
                closeGaps(in: try fetch(context))
            }
            context.insert(makeSnippetDuplicate(from: snippet))
            try save(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Makes room after `Int.max`, which an archive or another device can bring in: the values above zero
    /// become 1, 2, 3 and so on. Equal values stay equal. Zero, negative and missing values stay as they are,
    /// because the list puts a missing value first while other code reads it as zero.
    private static func closeGaps(in snippets: [Snippet]) {
        let used = Set(snippets.map(\.sortOrder).filter { $0 > 0 }).sorted()
        let closed = Dictionary(uniqueKeysWithValues: zip(used, 1...))
        for snippet in snippets {
            if let value = closed[snippet.sortOrder], value != snippet.sortOrder {
                snippet.sortOrder = value
            }
        }
    }
}
