//
//  ArenaWatcher.swift
//  HSTracker
//
//  Created by Francisco Moraes on 11/9/24.
//  Copyright © 2024 Benjamin Michotte. All rights reserved.
//

import Foundation

enum ArenaSessionState: Int {
    case invalid = -1,
         no_run,
         drafting,
         midrun,
         redrafting,
         editing_deck,
         rewards,
         midrun_redraft_pending
}

struct CompleteDeckEventArgs {
    let info: MirrorArenaInfo
}

struct RewardsEventArgs {
    let info: MirrorArenaInfo
}

struct HearthArenaChoicesChangedEventArgs {
    let choices: [MirrorCard]
    let heroCardId: String
    let currentSlot: Int
    let isUnderground: Bool
    let packages: [[MirrorCard]]
    let version: Int

    init(
        choices: [MirrorCard],
        heroCardId: String,
        currentSlot: Int,
        isUnderground: Bool,
        packages: [[MirrorCard]],
        version: Int
    ) {
        self.choices = choices
        self.heroCardId = heroCardId
        self.currentSlot = currentSlot
        self.isUnderground = isUnderground
        self.packages = packages
        self.version = version
    }

    init(
        choices: [MirrorCard],
        deck: MirrorDeck,
        currentSlot: Int,
        isUnderground: Bool,
        packages: [[MirrorCard]],
        version: Int
    ) {
        self.init(
            choices: choices,
            heroCardId: deck.hero as String,
            currentSlot: currentSlot,
            isUnderground: isUnderground,
            packages: packages,
            version: version
        )
    }
}

struct ArenaHeroChoicesChangedEventArgs {
    let choices: [MirrorCard]
    let isUnderground: Bool
    let version: Int
}

struct DeckEditChangedEventArgs {
    let deck: MirrorDeck
    let discardedCardIds: [String]
    let isUnderground: Bool
}

final class ArenaWatcher: Watcher {
    private var _prevSlot = -1
    private var _prevRedraftSlot = -1
    private var _prevChoices: [MirrorCard]?
    private var _prevPackages: [[MirrorCard]]?
    private var _prevChoicesVersion = -1
    private var _prevInfo: MirrorArenaInfo?
    private var _prevIsUnderground: Bool?
    private var _prevArenaSessionState = ArenaSessionState.invalid
    private var _prevDeckEditSignature: String?
    private var _discardTracker: ArenaDiscardTracker?
    private var _discardTrackerPoolSignature: String?
    private var _redraftOriginalDeckCardIds: [String]?
    private var _lastArenaProbeSignature: String?
    private let _arenaLogLock = NSLock()
    private var _arenaLogDeckCandidate = [String]()
    private var _arenaLogOriginalDeck: [String]?
    private var _arenaLogHeroCardId: String?
    private final let maxDeckSize = 30
    private final let maxRedraftDeckSize = 5
    
    private var _isDualClass = false

    public var onCompleteDeck: ((ArenaWatcher, CompleteDeckEventArgs) -> Void)?
    public var onRewards: ((RewardsEventArgs) -> Void)?
    public var onChoicesChanged: ((ArenaWatcher, ChoicesChangedEventArgs) -> Void)?
    public var onHearthArenaChoicesChanged: ((ArenaWatcher, HearthArenaChoicesChangedEventArgs) -> Void)?
    public var onDeckEditChanged: ((ArenaWatcher, DeckEditChangedEventArgs) -> Void)?
    public var onChoicePicked: ((ArenaWatcher) -> Void)?
    public var onDraftClosed: ((ArenaWatcher) -> Void)?
    public var onHeroChoicesChanged:
        ((ArenaWatcher, ArenaHeroChoicesChangedEventArgs) -> Void)?
    public var onHeroChoicePicked: ((ArenaWatcher) -> Void)?
    public var onHeroSelectionClosed: ((ArenaWatcher) -> Void)?
    public var onRedraftChoicesChanged: ((ArenaWatcher, RedraftChoicesChangedEventArgs) -> Void)?
    public var onCardPicked: ((ArenaWatcher, CardPickedEventArgs) -> Void)?
    public var onRedraftCardPicked: ((ArenaWatcher, RedraftCardPickedEventArgs) -> Void)?

    override init(delay: TimeInterval = 0.500) {
        super.init(delay: delay)
    }

    @discardableResult
    override func stop() -> Bool {
        let wasWatching = super.stop()
        if wasWatching {
            onDraftClosed?(self)
            onHeroSelectionClosed?(self)
        }
        return wasWatching
    }

    override func setup() {
        _prevSlot = -1
        _prevRedraftSlot = -1
        _prevInfo = nil
        _prevChoices = nil
        _prevChoicesVersion = -1
        _prevPackages = nil
        _prevIsUnderground = nil
        _prevArenaSessionState = .invalid
        _prevDeckEditSignature = nil
        _discardTracker = nil
        _discardTrackerPoolSignature = nil
        _redraftOriginalDeckCardIds = nil
        _lastArenaProbeSignature = nil
        _isDualClass = false
    }

    override func update() -> Bool {
        let arenaInfo = DeckImporter.fromArena(false)
        let draftChoices = MirrorHelper.getArenaDraftChoices()

        // Hearthstone can expose the hero offer while ArenaInfo still carries
        // values from the previous run, or before ArenaInfo exists at all.
        // Identify the offer by card type instead of relying only on
        // currentSlot/sessionState.
        if
            let draftChoices = draftChoices,
            isHeroChoiceOffer(draftChoices)
        {
            let isUnderground =
                arenaInfo?.isUnderground ?? _prevIsUnderground ?? false
            logHeroChoiceProbe(
                arenaInfo: arenaInfo,
                choices: draftChoices,
                isUnderground: isUnderground
            )
            if _prevChoicesVersion != draftChoices.version.intValue || _prevIsUnderground != isUnderground {
                if let arenaInfo {
                    let slot = arenaInfo.currentSlot.intValue
                    if slot > _prevSlot, _prevSlot >= 0, _prevIsUnderground == isUnderground {
                        heroPicked(arenaInfo)
                    }
                    _isDualClass = _isDualClass || (!arenaInfo.deck.heroPower.isEmpty && arenaInfo.deck.hero.isEmpty)
                    onChoicesChanged?(self, ChoicesChangedEventArgs(choices: draftChoices.choices,
                                                                   deck: arenaInfo.deck,
                                                                   slot: slot,
                                                                   isUnderground: isUnderground,
                                                                   packages: draftChoices.packages))
                }
                onHeroChoicesChanged?(
                    self,
                    ArenaHeroChoicesChangedEventArgs(
                        choices: draftChoices.choices,
                        isUnderground: isUnderground,
                        version: draftChoices.version.intValue
                    )
                )
            }
            _prevSlot = arenaInfo?.currentSlot.intValue ?? 0
            _prevChoices = draftChoices.choices
            _prevChoicesVersion = draftChoices.version.intValue
            _prevPackages = draftChoices.packages
            _prevIsUnderground = isUnderground
            _prevArenaSessionState =
                ArenaSessionState(
                    rawValue: arenaInfo?.sessionState.intValue ??
                        ArenaSessionState.invalid.rawValue
                ) ?? .invalid
            return false
        }

        guard let arenaInfo = arenaInfo else {
            let choiceIds = draftChoices?.choices.map(\.cardId) ?? []
            logArenaProbe(
                "arenaInfo=nil " +
                    "choiceVersion=\(draftChoices?.version.intValue ?? -1) " +
                    "choices=[\(choiceIds.joined(separator: ","))]"
            )
            presentDraftChoicesWithoutArenaInfo(draftChoices)
            return false
        }
        logArenaProbe(arenaInfo: arenaInfo, choices: draftChoices)
        
        if arenaInfo.sessionState.intValue == ArenaSessionState.midrun.rawValue {
            if _prevArenaSessionState == .drafting {
                let numCards = arenaInfo.deck.cards.reduce(0, { $0 + $1.count.intValue })
                if numCards == maxDeckSize {
                    // Dual-class drafts spend an extra slot on the hero power, so the
                    // final card lands one slot later.
                    let lastSlot = _isDualClass ? maxDeckSize + 1 : maxDeckSize
                    if _prevSlot == lastSlot {
                        cardPicked(arenaInfo)
                    }
                }
            }
            onCompleteDeck?(self, CompleteDeckEventArgs(info: arenaInfo))
            if arenaInfo.rewards.count > 0 {
                onRewards?(RewardsEventArgs(info: arenaInfo))
            }
            stop()
            return true
        }
        
        if arenaInfo.sessionState.intValue == ArenaSessionState.editing_deck.rawValue {
            return updateDeckEditing(arenaInfo)
        }
        
        if arenaInfo.sessionState.intValue == ArenaSessionState.redrafting.rawValue || arenaInfo.sessionState.intValue == ArenaSessionState.midrun_redraft_pending.rawValue {
            return updateRedraft(arenaInfo)
        }

        // A dual-class draft offers a hero power before it offers a hero.
        let isHeroPick = _prevSlot == 0 || (_isDualClass && _prevSlot == 1)
        _isDualClass = _isDualClass || (!arenaInfo.deck.heroPower.isEmpty && arenaInfo.deck.hero.isEmpty)

        // A new offer can arrive a poll after the slot changes. Clear the old overlay
        // immediately and report the pick while its previous choices are still available.
        if _prevSlot >= 0,
           arenaInfo.currentSlot.intValue > _prevSlot,
           _prevIsUnderground == arenaInfo.isUnderground {
            if isHeroPick {
                heroPicked(arenaInfo)
            } else {
                cardPicked(arenaInfo)
            }
            _prevSlot = arenaInfo.currentSlot.intValue
        }

        guard
            let choices = draftChoices,
            choices.choices.count > 0
        else {
            return false
        }
        
        if
            _prevChoicesVersion == choices.version.intValue,
            _prevIsUnderground == arenaInfo.isUnderground
        {
            return false
        }
        
        onChoicesChanged?(self, ChoicesChangedEventArgs(choices: choices.choices,
                                                        deck: arenaInfo.deck,
                                                        slot: arenaInfo.currentSlot.intValue,
                                                        isUnderground: arenaInfo.isUnderground,
                                                        packages: choices.packages))

        if arenaInfo.currentSlot.intValue == 0 {
            onHeroChoicesChanged?(
                self,
                ArenaHeroChoicesChangedEventArgs(
                    choices: choices.choices,
                    isUnderground: arenaInfo.isUnderground,
                    version: choices.version.intValue
                )
            )
        } else {
            onHearthArenaChoicesChanged?(
                self,
                HearthArenaChoicesChangedEventArgs(
                    choices: choices.choices,
                    deck: arenaInfo.deck,
                    currentSlot: arenaInfo.currentSlot.intValue,
                    isUnderground: arenaInfo.isUnderground,
                    packages: choices.packages,
                    version: choices.version.intValue
                )
            )
        }
        _prevSlot = arenaInfo.currentSlot.intValue
        _prevRedraftSlot = -1
        _prevInfo = arenaInfo
        _prevChoices = choices.choices
        _prevChoicesVersion = choices.version.intValue
        _prevPackages = choices.packages
        _prevIsUnderground = arenaInfo.isUnderground
        _prevArenaSessionState = ArenaSessionState(rawValue: arenaInfo.sessionState.intValue) ?? .invalid
        return false
    }

    private func isHeroChoiceOffer(
        _ choices: MirrorDraftChoices
    ) -> Bool {
        choices.choices.count == 3 &&
            choices.choices.allSatisfy {
                Cards.hero(byId: $0.cardId) != nil
            }
    }

    private func logArenaProbe(_ value: String) {
        guard value != _lastArenaProbeSignature else { return }
        _lastArenaProbeSignature = value
        logger.info("Arena watcher probe \(value)")
    }

    private func logArenaProbe(
        arenaInfo: MirrorArenaInfo,
        choices: MirrorDraftChoices?
    ) {
        let choiceIds = choices?.choices.map(\.cardId) ?? []
        let value = [
            "session=\(arenaInfo.sessionState.intValue)",
            "slot=\(arenaInfo.currentSlot.intValue)",
            "deckCards=\(expandedCardIds(arenaInfo.deck).count)",
            "underground=\(arenaInfo.isUnderground)",
            "choiceVersion=\(choices?.version.intValue ?? -1)",
            "choices=[\(choiceIds.joined(separator: ","))]"
        ].joined(separator: " ")
        logArenaProbe(value)
    }

    private func logHeroChoiceProbe(
        arenaInfo: MirrorArenaInfo?,
        choices: MirrorDraftChoices,
        isUnderground: Bool
    ) {
        let choiceIds = choices.choices.map(\.cardId)
        let value = [
            "heroOffer",
            "session=\(arenaInfo?.sessionState.intValue ?? -1)",
            "slot=\(arenaInfo?.currentSlot.intValue ?? -1)",
            "underground=\(isUnderground)",
            "choiceVersion=\(choices.version.intValue)",
            "choices=[\(choiceIds.joined(separator: ","))]"
        ].joined(separator: " ")
        logArenaProbe(value)
    }

    private func presentDraftChoicesWithoutArenaInfo(
        _ draftChoices: MirrorDraftChoices?
    ) {
        guard
            let draftChoices = draftChoices,
            !draftChoices.choices.isEmpty,
            let heroCardId = arenaLogHeroCardId()
        else {
            return
        }

        let isUnderground = _prevIsUnderground ?? false
        guard
            _prevChoicesVersion != draftChoices.version.intValue ||
            _prevIsUnderground != isUnderground
        else {
            return
        }

        if _prevSlot == 0 {
            onHeroChoicePicked?(self)
        }
        let currentSlot = max(_prevSlot + 1, 1)
        logger.info(
            "Arena watcher recovered early card offer from Arena.log " +
            "hero=\(heroCardId) slot=\(currentSlot)."
        )
        onHearthArenaChoicesChanged?(
            self,
            HearthArenaChoicesChangedEventArgs(
                choices: draftChoices.choices,
                heroCardId: heroCardId,
                currentSlot: currentSlot,
                isUnderground: isUnderground,
                packages: draftChoices.packages,
                version: draftChoices.version.intValue
            )
        )

        _prevSlot = currentSlot
        _prevChoices = draftChoices.choices
        _prevChoicesVersion = draftChoices.version.intValue
        _prevPackages = draftChoices.packages
        _prevIsUnderground = isUnderground
        _prevArenaSessionState = .drafting
    }

    func observeArenaLog(_ line: String) {
        let cardMarker =
            "DraftManager.OnChoicesAndContents - Draft deck contains card "
        let chosenHeroMarker = "DraftManager.OnChosen(): hero="
        let deckHeroMarker = "Hero Card ="
        _arenaLogLock.lock()
        defer { _arenaLogLock.unlock() }

        if let range = line.range(of: chosenHeroMarker) {
            _arenaLogHeroCardId = Self.firstToken(
                in: String(line[range.upperBound...])
            )
        } else if let range = line.range(of: deckHeroMarker) {
            _arenaLogHeroCardId = Self.firstToken(
                in: String(line[range.upperBound...])
            )
        }

        if line.contains(
            "DraftManager.OnChoicesAndContents - Draft Deck ID:"
        ) {
            _arenaLogDeckCandidate.removeAll(keepingCapacity: true)
        } else if let range = line.range(of: cardMarker) {
            let cardId = line[range.upperBound...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cardId.isEmpty {
                _arenaLogDeckCandidate.append(cardId)
            }
        } else if line.contains("SetDraftMode - REDRAFTING"),
                  !_arenaLogDeckCandidate.isEmpty,
                  _arenaLogDeckCandidate.count <= maxDeckSize {
            _arenaLogOriginalDeck = _arenaLogDeckCandidate
            logger.info(
                "Arena deck edit captured " +
                "\(_arenaLogDeckCandidate.count) original deck rows from " +
                "Arena.log."
            )
        }
    }

    private static func firstToken(in value: String) -> String? {
        value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init)
    }

    private func arenaLogHeroCardId() -> String? {
        _arenaLogLock.lock()
        let heroCardId = _arenaLogHeroCardId
        _arenaLogLock.unlock()
        return heroCardId
    }

    private func updateDeckEditing(_ arenaInfo: MirrorArenaInfo) -> Bool {
        let poolCardCount = arenaInfo.redraftDeck.cards.reduce(
            0,
            { $0 + $1.count.intValue }
        )
        if poolCardCount == maxDeckSize {
            if _prevRedraftSlot == maxRedraftDeckSize - 1 {
                redraftLastCardPicked(arenaInfo)
                _prevRedraftSlot = -1
            }
            _prevDeckEditSignature = nil
            _discardTracker = nil
            _discardTrackerPoolSignature = nil
            return false
        }

        let currentDeckCardIds = expandedCardIds(arenaInfo.deck)
        let initialDiscardCardIds = expandedCardIds(arenaInfo.redraftDeck)
        guard
            currentDeckCardIds.count == maxDeckSize,
            initialDiscardCardIds.count == maxRedraftDeckSize
        else {
            return false
        }
        let recoveredOriginalDeckCardIds = arenaLogOriginalDeck(
            currentDeckCardIds: currentDeckCardIds
        )
        let reliableOriginalDeckCardIds =
            _redraftOriginalDeckCardIds ?? recoveredOriginalDeckCardIds
        let originalDeckCardIds =
            reliableOriginalDeckCardIds ?? currentDeckCardIds
        let hasReliablePool = reliableOriginalDeckCardIds != nil
        let poolSignature = originalDeckCardIds.joined(separator: ",")
        let signature = [
            deckSignature(arenaInfo.deck),
            deckSignature(arenaInfo.redraftDeck),
            poolSignature,
            arenaInfo.isUnderground ? "underground" : "arena"
        ].joined(separator: "|")
        guard signature != _prevDeckEditSignature else {
            return false
        }

        if
            _discardTracker == nil ||
            _discardTrackerPoolSignature != poolSignature
        {
            _discardTracker = ArenaDiscardTracker(
                originalDeckCardIds: originalDeckCardIds,
                initialDiscardCardIds: initialDiscardCardIds,
                currentDeckCardIds: currentDeckCardIds
            )
            _discardTrackerPoolSignature = poolSignature
            if
                hasReliablePool,
                let cachedCardIds = UserDefaults.standard.stringArray(
                    forKey: discardCacheKey(arenaInfo.redraftDeck)
                )
            {
                _discardTracker?.restoreDiscardedCardIds(cachedCardIds)
            }
        } else if !_discardTracker!.update(
            currentDeckCardIds: currentDeckCardIds
        ) {
            logger.warning(
                "Arena deck edit could not reconcile the current 30-card " +
                "deck with its original 35-card pool."
            )
        }
        guard
            let discardedCardIds = _discardTracker?.discardedCardIds,
            discardedCardIds.count == maxRedraftDeckSize
        else {
            return false
        }
        if hasReliablePool {
            UserDefaults.standard.set(
                discardedCardIds,
                forKey: discardCacheKey(arenaInfo.redraftDeck)
            )
        }

        _prevDeckEditSignature = signature
        _prevArenaSessionState = .editing_deck
        _prevIsUnderground = arenaInfo.isUnderground
        onDeckEditChanged?(
            self,
            DeckEditChangedEventArgs(
                deck: arenaInfo.deck,
                discardedCardIds: discardedCardIds,
                isUnderground: arenaInfo.isUnderground
            )
        )
        return false
    }

    private func arenaLogOriginalDeck(
        currentDeckCardIds: [String]
    ) -> [String]? {
        _arenaLogLock.lock()
        let originalRows = _arenaLogOriginalDeck
        _arenaLogLock.unlock()
        guard let originalRows = originalRows else {
            return nil
        }

        return ArenaDiscardTracker.inferOriginalDeckCardIds(
            originalDeckRows: originalRows,
            currentDeckCardIds: currentDeckCardIds
        )
    }

    private func expandedCardIds(_ deck: MirrorDeck) -> [String] {
        deck.cards.flatMap {
            Array(repeating: $0.cardId, count: $0.count.intValue)
        }
    }

    private func discardCacheKey(_ redraftDeck: MirrorDeck) -> String {
        "heartharena.deck-edit.discard.\(redraftDeck.id.int64Value)"
    }

    private func deckSignature(_ deck: MirrorDeck) -> String {
        let cards = deck.cards
            .map { "\($0.cardId):\($0.count.intValue)" }
            .sorted()
            .joined(separator: ",")
        return "\(deck.hero)|\(cards)"
    }
    
    private func updateRedraft(_ arenaInfo: MirrorArenaInfo) -> Bool {
        _discardTracker = nil
        _discardTrackerPoolSignature = nil
        let originalDeckCardIds = expandedCardIds(arenaInfo.deck)
        if originalDeckCardIds.count == maxDeckSize {
            _redraftOriginalDeckCardIds = originalDeckCardIds
        }
        let redraftSlot = arenaInfo.redraftCurrentSlot.intValue
        
        guard let choices = MirrorHelper.getArenaDraftChoices(), choices.choices.count > 0 else {
            return false
        }
        
        if _prevInfo != nil && redraftSlot <= _prevRedraftSlot && _prevIsUnderground == arenaInfo.isUnderground && _prevChoicesVersion == choices.version.intValue {
            return false
        }
        onRedraftChoicesChanged?(self, RedraftChoicesChangedEventArgs(choices: choices.choices,
                                                                      deck: arenaInfo.deck,
                                                                      redraftDeck: arenaInfo.redraftDeck,
                                                                      slot: redraftSlot,
                                                                      losses: arenaInfo.losses.intValue,
                                                                      isUnderground: arenaInfo.isUnderground))
        
        if
            _prevRedraftSlot >= 0,
            redraftSlot > _prevRedraftSlot,
            _prevIsUnderground == arenaInfo.isUnderground
        {
            redraftCardPicked(arenaInfo)
        }

        onHearthArenaChoicesChanged?(
            self,
            HearthArenaChoicesChangedEventArgs(
                choices: choices.choices,
                deck: arenaInfo.deck,
                currentSlot: redraftSlot + 1,
                isUnderground: arenaInfo.isUnderground,
                packages: choices.packages,
                version: choices.version.intValue
            )
        )
        
        _prevSlot = -1
        _prevRedraftSlot = redraftSlot
        _prevInfo = arenaInfo
        _prevChoices = choices.choices
        _prevChoicesVersion = choices.version.intValue
        _prevPackages = choices.packages
        _prevIsUnderground = arenaInfo.isUnderground
        _prevArenaSessionState = ArenaSessionState(rawValue: arenaInfo.sessionState.intValue) ?? .invalid
        return false
    }
    
    private func heroPicked(_ arenaInfo: MirrorArenaInfo) {
        onHeroChoicePicked?(self)
        guard let prevChoices = _prevChoices else { return }

        if let hero = prevChoices.first(where: { $0.cardId == arenaInfo.deck.hero }) {
            onCardPicked?(self, CardPickedEventArgs(picked: ArenaPickedCard(mirror: hero),
                                                    choices: prevChoices,
                                                    deck: arenaInfo.deck,
                                                    slot: arenaInfo.currentSlot.intValue - 1,
                                                    isUnderground: arenaInfo.isUnderground,
                                                    pickedPackage: nil))
            return
        }

        // No choice matched the deck's hero, so this was the hero-power half of a
        // dual-class draft.
        _isDualClass = true
        if let heroPower = prevChoices.first(where: { $0.cardId == arenaInfo.deck.heroPower }) {
            onCardPicked?(self, CardPickedEventArgs(picked: ArenaPickedCard(mirror: heroPower),
                                                    choices: prevChoices,
                                                    deck: arenaInfo.deck,
                                                    slot: arenaInfo.currentSlot.intValue - 1,
                                                    isUnderground: arenaInfo.isUnderground,
                                                    pickedPackage: nil))
        }
    }

    private func cardPicked(_ arenaInfo: MirrorArenaInfo) {
        onChoicePicked?(self)
        let prevDeck = _prevInfo?.deck.cards ?? [MirrorCard]()
        let currDeck = arenaInfo.deck.cards

        var addedCards = currDeck.filter { cd in
            !prevDeck.contains(where: { pd in pd.cardId == cd.cardId && pd.count.intValue == cd.count.intValue })
        }

        // A package pick adds several cards at once. Find the package that was fully
        // added and take it out of the running, so the card the player actually
        // clicked is what remains.
        var usedPackage: [MirrorCard]?
        if let packages = _prevPackages {
            for package in packages {
                let packageFullyAdded = package.allSatisfy { pkgCard in
                    let currCount = currDeck.first(where: { $0.cardId == pkgCard.cardId })?.count.intValue ?? 0
                    let prevCount = prevDeck.first(where: { $0.cardId == pkgCard.cardId })?.count.intValue ?? 0
                    return (currCount - prevCount) >= pkgCard.count.intValue
                }
                if packageFullyAdded {
                    usedPackage = package
                    break
                }
            }
        }

        if let usedPackage {
            for card in usedPackage {
                if let index = addedCards.firstIndex(where: { $0.cardId == card.cardId }) {
                    addedCards.remove(at: index)
                }
            }
        }

        guard let picked = addedCards.first else { return }

        onCardPicked?(self, CardPickedEventArgs(picked: ArenaPickedCard(mirror: picked, count: 1),
                                                choices: _prevChoices ?? [MirrorCard](),
                                                deck: arenaInfo.deck,
                                                slot: arenaInfo.currentSlot.intValue - 1,
                                                isUnderground: arenaInfo.isUnderground,
                                                pickedPackage: usedPackage))
    }

    private func redraftCardPicked(_ arenaInfo: MirrorArenaInfo) {
        onChoicePicked?(self)
        guard let pick = newRedraftCard(arenaInfo) else { return }

        onRedraftCardPicked?(self, RedraftCardPickedEventArgs(picked: ArenaPickedCard(mirror: pick, count: 1),
                                                              choices: _prevChoices ?? [MirrorCard](),
                                                              deck: arenaInfo.deck,
                                                              redraftDeck: arenaInfo.redraftDeck,
                                                              slot: arenaInfo.redraftCurrentSlot.intValue - 1,
                                                              losses: arenaInfo.losses.intValue,
                                                              isUnderground: arenaInfo.isUnderground))
    }

    private func redraftLastCardPicked(_ arenaInfo: MirrorArenaInfo) {
        onChoicePicked?(self)
        onDraftClosed?(self)
        guard let pick = newRedraftCard(arenaInfo) else { return }

        // On the last redraft pick the game has already folded the redrafted cards
        // into arenaInfo.deck, giving a 35-card deck. _prevInfo still holds the deck
        // as it was before the pick, which is what consumers expect.
        let deck = _prevInfo?.deck ?? arenaInfo.deck

        onRedraftCardPicked?(self, RedraftCardPickedEventArgs(picked: ArenaPickedCard(mirror: pick, count: 1),
                                                              choices: _prevChoices ?? [MirrorCard](),
                                                              deck: deck,
                                                              redraftDeck: arenaInfo.redraftDeck,
                                                              slot: arenaInfo.redraftCurrentSlot.intValue - 1,
                                                              losses: arenaInfo.losses.intValue,
                                                              isUnderground: arenaInfo.isUnderground))
    }

    private func newRedraftCard(_ arenaInfo: MirrorArenaInfo) -> MirrorCard? {
        guard let prevRedraft = _prevInfo?.redraftDeck.cards else { return nil }
        return arenaInfo.redraftDeck.cards.first { card in
            !prevRedraft.contains(where: { $0.cardId == card.cardId && $0.count.intValue == card.count.intValue })
        }
    }
}
