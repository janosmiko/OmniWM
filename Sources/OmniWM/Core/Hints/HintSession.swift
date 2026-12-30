// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

enum HintClick: Equatable, Sendable {
    case left
    case right

    var toggled: HintClick {
        self == .left ? .right : .left
    }
}

struct HintSession: Sendable {
    struct Item: Equatable, Sendable {
        let title: String
        let clicks: Set<HintClick>
    }

    struct Shown: Equatable, Sendable {
        let index: Int
        let label: String
        let typed: Int
    }

    enum Key: Equatable, Sendable {
        case character(Character)
        case backspace
        case returnKey
        case tab
        case escape
    }

    enum Outcome: Equatable, Sendable {
        case unchanged
        case updated
        case ended
        case chosen(Int)
    }

    private let characters: [Character]
    private(set) var click: HintClick
    private(set) var searchText: String?
    private(set) var acceptsNewItems = true
    private(set) var items: [Item] = []
    private var labels: [(index: Int, label: String)] = []
    private var typed = ""
    private var isFiltered = false

    init(characters: [Character], click: HintClick) {
        self.characters = characters
        self.click = click
    }

    var shown: [Shown] {
        labels
            .filter { items[$0.index].clicks.contains(click) && $0.label.hasPrefix(typed) }
            .map { Shown(index: $0.index, label: $0.label, typed: typed.count) }
    }

    mutating func setItems(_ items: [Item]) {
        guard acceptsNewItems else { return }
        // An item without a label is dropped, so that Return never clicks an element that was not shown.
        self.items = Array(items.prefix(HintLabels.labels(count: items.count, characters: characters).count))
        labelMatches()
    }

    mutating func handle(_ key: Key) -> Outcome {
        if items.isEmpty {
            return key == .escape ? .ended : .unchanged
        }
        switch key {
        case let .character(character):
            return searchText == nil ? type(character) : search(character)
        case .backspace:
            return removeLast()
        case .returnKey:
            return confirmSearch()
        case .tab:
            click = click.toggled
            if shown.isEmpty { typed = "" }
            return .updated
        case .escape:
            guard searchText != nil || isFiltered else { return .ended }
            endSearch()
            return .updated
        }
    }

    private mutating func type(_ character: Character) -> Outcome {
        if character == "/" {
            endSearch()
            searchText = ""
            acceptsNewItems = false
            return .updated
        }
        let candidate = typed + character.lowercased()
        let matches = shown.filter { $0.label.hasPrefix(candidate) }
        guard !matches.isEmpty else { return .unchanged }
        acceptsNewItems = false
        if let match = matches.first(where: { $0.label == candidate }) {
            return .chosen(match.index)
        }
        typed = candidate
        return .updated
    }

    private mutating func search(_ character: Character) -> Outcome {
        searchText?.append(character)
        labelMatches()
        return .updated
    }

    private mutating func removeLast() -> Outcome {
        if let text = searchText {
            searchText = text.isEmpty ? nil : String(text.dropLast())
            labelMatches()
            return .updated
        }
        guard !typed.isEmpty else { return .unchanged }
        typed.removeLast()
        return .updated
    }

    private mutating func confirmSearch() -> Outcome {
        guard let text = searchText else { return .unchanged }
        let matches = shown
        guard let first = matches.first else { return .unchanged }
        if matches.count == 1 { return .chosen(first.index) }
        searchText = nil
        isFiltered = !text.isEmpty
        return .updated
    }

    private mutating func endSearch() {
        searchText = nil
        typed = ""
        isFiltered = false
        labelMatches()
    }

    // Items of the other click keep a place, so that Tab changes no label.
    private mutating func labelMatches() {
        let matches = items.indices.filter(matchesSearch)
        labels = Array(zip(matches, HintLabels.labels(count: matches.count, characters: characters)))
    }

    private func matchesSearch(_ index: Int) -> Bool {
        guard let searchText, !searchText.isEmpty else { return true }
        return items[index].title.range(of: searchText, options: .caseInsensitive) != nil
    }
}
