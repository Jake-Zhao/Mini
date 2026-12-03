import Foundation

/// App-local adapter selection. Names and advertised services only qualify a
/// discovery; they cannot override a remembered Core Bluetooth identifier.
public struct OBDAdapterSelection {
    public enum WindowResult: Equatable {
        case retry, connect(UUID), choose
    }

    private enum Preference: Equatable { case automatic, manual, bound(UUID) }
    private enum FirstDiscovery { case none, observed(UUID), probing(UUID) }

    private var preference: Preference
    private var firstDiscovery: FirstDiscovery = .none
    public private(set) var isReselecting = false

    public init(savedValue: String?) {
        if let savedValue {
            // A malformed preference is not permission to auto-bind again.
            preference = UUID(uuidString: savedValue).map(Preference.bound) ?? .manual
        } else {
            preference = .automatic
        }
    }

    public var savedValue: String? {
        switch preference {
        case .automatic: return nil
        case .manual: return "manual"
        case let .bound(id): return id.uuidString
        }
    }

    public var boundID: UUID? {
        if case let .bound(id) = preference { return id }
        return nil
    }

    public var requiresChoice: Bool { isReselecting || preference == .manual }
    public var reconnectID: UUID? { isReselecting ? nil : boundID }

    /// Returns whether this is a candidate for this search. Latch ambiguity as
    /// soon as a second identifier appears, even if this window is interrupted.
    public mutating func observe(_ id: UUID, hasAdapterHint: Bool) -> Bool {
        if let reconnectID { return id == reconnectID }
        guard hasAdapterHint || id == boundID else { return false }
        if preference == .automatic {
            switch firstDiscovery {
            case .none: firstDiscovery = .observed(id)
            case let .observed(first) where first != id:
                preference = .manual
                resetDiscovery()
            default: break
            }
        }
        return true
    }

    public mutating func finishDiscovery() -> WindowResult {
        if requiresChoice { return .choose }
        if case let .observed(id) = firstDiscovery {
            firstDiscovery = .probing(id)
            return .connect(id)
        }
        return .retry
    }

    public mutating func confirmChannel(for id: UUID) -> Bool {
        guard case let .probing(candidate) = firstDiscovery, candidate == id else { return false }
        preference = .bound(id)
        resetDiscovery()
        return true
    }

    public mutating func resetDiscovery() { firstDiscovery = .none }

    public mutating func beginChoice() {
        resetDiscovery()
        if boundID == nil { preference = .manual } else { isReselecting = true }
    }

    public mutating func cancelReselection() {
        isReselecting = false
        resetDiscovery()
    }

    /// The caller supplies an identifier from the current discovery list.
    public mutating func choose(_ id: UUID) -> Bool {
        guard requiresChoice else { return false }
        preference = .bound(id)
        cancelReselection()
        return true
    }

    public mutating func forget() {
        // Unbinding must not silently auto-bind another nearby car or the old
        // one on the next cold launch. The user can choose either explicitly.
        preference = .manual
        cancelReselection()
    }
}
