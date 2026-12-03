import Foundation
import JakeCore

public struct NavigationRunState {
    public enum Phase: Equatable {
        case idle, calculating, awaitingGPSData, guiding(WhiteBladeGuidance), unavailable, arrived, stopped
        case stopNotConfirmed, failed(DriveNavigationProblem)
    }

    public private(set) var session: UUID?
    public private(set) var phase: Phase = .idle
    private var revision: UInt64 = 0
    private var gpsConfirmed = false
    private(set) var hasStartedGPS = false

    public init() {}

    public var guidance: WhiteBladeGuidance {
        if case let .guiding(sample) = phase { return sample }
        return .empty
    }

    public mutating func begin(_ session: UUID) {
        self = NavigationRunState()
        self.session = session
        phase = .calculating
    }

    public mutating func gpsStarted(session: UUID, revision: UInt64) {
        guard session == self.session, self.revision == revision, revision != 0, !gpsConfirmed else { return }
        gpsConfirmed = true
        hasStartedGPS = true
        phase = .awaitingGPSData
    }

    public mutating func consume(_ event: DriveNavigationEvent) {
        switch event {
        case let .calculating(session, revision):
            guard session == self.session, revision > self.revision else { return }
            self.revision = revision
            gpsConfirmed = false
            phase = .calculating
        case let .progress(session, revision, guidance):
            guard session == self.session, revision == self.revision, gpsConfirmed else { return }
            phase = .guiding(guidance)
        case let .guidanceUnavailable(session, revision):
            guard session == self.session, revision == self.revision, gpsConfirmed else { return }
            phase = .unavailable
        case let .arrived(session):
            guard session == self.session else { return }
            self.session = nil
            phase = .arrived
        case let .failed(session, reason):
            guard session == self.session else { return }
            self.session = nil
            phase = .failed(reason)
        }
    }

    public mutating func stopped(confirmed: Bool) {
        session = nil
        gpsConfirmed = false
        hasStartedGPS = false
        phase = confirmed ? .stopped : .stopNotConfirmed
    }
}
