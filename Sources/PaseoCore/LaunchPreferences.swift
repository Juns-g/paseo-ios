// The remembered choice follows paseo/packages/app/src/create-agent-preferences/preferences.ts
// (Apache-2.0, Copyright (c) 2025-present Mohamed Boudra): the last provider, and per provider its
// model, mode and thinking option per model. Favourites and the single resolver every new chat uses
// follow the Paseo fork of Monocode (a18f3371, new_chat_choice.rs and the model picker's star; MIT).
import Foundation

/// A provider's model, as favourites are kept.
public struct ModelKey: Codable, Hashable, Sendable {
    public var provider: String
    public var model: String

    public init(provider: String, model: String) {
        self.provider = provider
        self.model = model
    }
}

/// What a new conversation starts with.
public struct LaunchChoice: Equatable, Sendable {
    public var provider: String?
    public var model: String?
    public var mode: String?
    public var thinking: String?

    public init(provider: String? = nil, model: String? = nil, mode: String? = nil, thinking: String? = nil) {
        self.provider = provider
        self.model = model
        self.mode = mode
        self.thinking = thinking
    }
}

/// New-chat defaults and starred models, kept on this phone for every host.
public struct LaunchPreferences: Codable, Equatable, Sendable {
    public struct ProviderPreference: Codable, Equatable, Sendable {
        public var model: String?
        public var mode: String?
        public var thinkingByModel: [String: String] = [:]
    }

    /// The provider last started.
    public var provider: String?
    public var providers: [String: ProviderPreference] = [:]
    /// Starred models, newest last.
    public var favorites: [ModelKey] = []

    public init() {}

    // MARK: Favourites

    public func isFavorite(_ model: String, of provider: String) -> Bool {
        favorites.contains(ModelKey(provider: provider, model: model))
    }

    public mutating func toggleFavorite(_ model: String, of provider: String) {
        let key = ModelKey(provider: provider, model: model)
        if let index = favorites.firstIndex(of: key) { favorites.remove(at: index) } else { favorites.append(key) }
    }

    /// The provider's starred models in the order they were starred, then the rest in the
    /// catalog's order. Stars for models the host no longer offers are left out.
    public func arrange(_ models: [ModelInfo], of provider: String) -> (favorites: [ModelInfo], others: [ModelInfo]) {
        let byID = Dictionary(models.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let starred = favorites.filter { $0.provider == provider }.compactMap { byID[$0.model] }
        let ids = Set(starred.map(\.id))
        return (starred, models.filter { !ids.contains($0.id) })
    }

    // MARK: Remembered choice

    public mutating func remember(_ choice: LaunchChoice) {
        guard let provider = choice.provider else { return }
        self.provider = provider
        var preference = providers[provider] ?? ProviderPreference()
        if let model = choice.model {
            preference.model = model
            if let thinking = choice.thinking { preference.thinkingByModel[model] = thinking }
        }
        preference.mode = choice.mode
        providers[provider] = preference
    }

    /// The one answer to "what does a new chat start with": the last provider while it is usable,
    /// else the first usable one; within it the remembered model, mode and thinking where the host
    /// still offers them, else the provider's own defaults.
    public func choice(among available: [ProviderInfo]) -> LaunchChoice {
        let usable = available.filter(\.isUsable)
        guard let provider = usable.first(where: { $0.id == provider }) ?? usable.first else { return LaunchChoice() }
        let remembered = providers[provider.id]
        let choice = Self.resolve(provider, model: remembered?.model, mode: remembered?.mode, thinking: nil)
        // The thinking option remembered for the model it lands on (not one picked for another model).
        return Self.resolve(provider, model: choice.model, mode: choice.mode,
                            thinking: choice.model.flatMap { remembered?.thinkingByModel[$0] })
    }

    /// The provider with each wanted setting it offers, else its defaults.
    public static func resolve(_ provider: ProviderInfo, model: String?, mode: String?, thinking: String?) -> LaunchChoice {
        let chosen = provider.models.first { $0.id == model }
            ?? provider.models.first(where: \.isDefault) ?? provider.models.first
        let modes = provider.modes.map(\.id)
        let thinkingIDs = chosen?.thinkingOptions.map(\.id) ?? []
        return LaunchChoice(
            provider: provider.id,
            model: chosen?.id,
            mode: [mode, provider.defaultModeId].compactMap { $0 }.first(where: modes.contains) ?? modes.first,
            thinking: [thinking, chosen?.defaultThinkingOptionId].compactMap { $0 }.first(where: thinkingIDs.contains))
    }

    // MARK: Storage

    private static let key = "paseo.launchPreferences"

    public static func load(from defaults: UserDefaults = .standard) -> LaunchPreferences {
        guard let data = defaults.data(forKey: key),
              let preferences = try? JSONDecoder().decode(LaunchPreferences.self, from: data) else { return LaunchPreferences() }
        return preferences
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}
