import Foundation

public struct DocumentInlineMarkdown: Codable {
    public struct Entity: Codable {
        public enum Kind: Codable, Equatable {
            case Bold, Italic, Code, Strikethrough, Spoiler
            case Pre(language: String?)
            case BlockQuote(isCollapsed: Bool)
            case TextUrl(url: String)
        }

        public let range: Range<Int>
        public let type: Kind

        public init(range: Range<Int>, type: Kind) {
            self.range = range
            self.type = type
        }
    }

    public let text: String
    public let entities: [Entity]
    public let wantsPage: Bool

    public init(text: String, entities: [Entity], wantsPage: Bool) {
        self.text = text
        self.entities = entities
        self.wantsPage = wantsPage
    }

    public var isValid: Bool {
        guard text.utf8.count <= DocumentTextPolicy.maximumInputBytes, entities.count <= DocumentTextPolicy.maximumRuns else { return false }
        let units = Array(text.utf16)
        guard units.count <= DocumentTextPolicy.maximumTextUnits, !units.contains(0xfffc) else { return false }
        var end = 0
        for entity in entities {
            guard entity.range.lowerBound >= end, entity.range.upperBound <= units.count, !entity.range.isEmpty,
                  DocumentUTF16.boundary(entity.range.lowerBound, in: units), DocumentUTF16.boundary(entity.range.upperBound, in: units) else { return false }
            switch entity.type {
            case let .TextUrl(url): guard DocumentTextPolicy.safeLink(url) != nil else { return false }
            case let .Pre(language): guard (language?.utf8.count ?? 0) <= 256 else { return false }
            default: break
            }
            end = entity.range.upperBound
        }
        return true
    }
}
