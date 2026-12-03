import XCTest
@testable import JakeCore

/// Deterministic replay of production handlers, not a simulated CBPeripheral.
final class LiveOBDReplayTests: XCTestCase {
    func testOldTimeoutCannotTakeNextPendingCommand() throws {
        var channel = ELMCommandChannel()
        channel.open(1)
        let a = try XCTUnwrap(channel.begin("ATE0", session: 1))
        XCTAssertEqual(channel.receive(Array("OK>".utf8), session: 1), [.reply(a, .text("OK"))])
        let b = try XCTUnwrap(channel.begin("010C0D", session: 1))
        XCTAssertFalse(channel.timeout(a), "an already answered command's scheduled deadline is obsolete")
        let text = "7E806410C14420D38\r"
        XCTAssertEqual(channel.receive(Array((text + ">").utf8), session: 1), [.reply(b, .text(text))])
    }

    func testLeadingPromptInSameNotificationPreservesMode01Data() throws {
        var replay = PollReplay()
        try replay.initialize()

        let ticket = try replay.write("010C0D")
        let data = "7E806410C14420D38\r"
        let events = replay.channel.receive(Array((">" + data + ">").utf8), session: 1)
        XCTAssertEqual(events, [.ignoredPrompt(.text("")), .reply(ticket, .text(data))])
        for case let .reply(_, payload) in events {
            _ = replay.poll.reply(payload, at: replay.now)
        }
        XCTAssertEqual(replay.poll.telemetry.speed?.value, 56)
        XCTAssertEqual(replay.poll.telemetry.rpm?.value, 1296.5)
    }

    func testTimelyMode01SurvivesEverySplitAroundEmptyPrompts() throws {
        let body = "7E806410C14420D38\r"
        let bytes = Array(("> \t\r\n>" + body + ">\r>").utf8)
        for split in 0...bytes.count {
            var channel = ELMCommandChannel()
            channel.open(1)
            let ticket = try XCTUnwrap(channel.begin("010C0D", session: 1))
            let events = channel.receive(Array(bytes[..<split]), session: 1)
                + channel.receive(Array(bytes[split...]), session: 1)
            XCTAssertEqual(events, [.ignoredPrompt(.text("")), .ignoredPrompt(.text(" \t\r\n")),
                                    .reply(ticket, .text(body)), .ignoredPrompt(.text("\r"))], "split \(split)")
        }
    }

    func testSeparateBlankNotificationsKeepMode01Pending() throws {
        var replay = PollReplay()
        try replay.initialize()

        let ticket = try replay.write("010C0D")
        for blank in ["", "\r", "\n", "\r\n", " \t\r\n"] {
            XCTAssertEqual(replay.channel.receive(Array((blank + ">").utf8), session: 1), [.ignoredPrompt(.text(blank))])
            XCTAssertEqual(replay.channel.pending, ticket)
            guard replay.channel.pending == ticket else { throw PollReplay.ReplayError.noQuery }
            XCTAssertNil(replay.channel.begin("010C0D", session: 1))
        }
        _ = try replay.deliver("7E806410C14420D38\r", to: ticket, after: 0.05)
        XCTAssertEqual(replay.poll.telemetry.speed?.value, 56)
        XCTAssertEqual(replay.poll.telemetry.rpm?.value, 1296.5)
    }

    func testBlankPromptBeforeELMAcknowledgementDoesNotTakeTicket() throws {
        var channel = ELMCommandChannel()
        channel.open(1)
        let ticket = try XCTUnwrap(channel.begin("ATE0", session: 1))
        let events = channel.receive(Array("\r\n>OK\r>".utf8), session: 1)
        XCTAssertEqual(events, [.ignoredPrompt(.text("\r\n")), .reply(ticket, .text("OK\r"))])
    }

    func testBlankDrainDoesNotAssignLateMode01DataToNextTicket() throws {
        var replay = PollReplay()
        try replay.initialize()
        try replay.readMode01()
        try replay.gearRound("618F10562DA2E0803\r")
        let old = try replay.write("010C0D")
        let session = old.session
        replay.now += 1.5
        XCTAssertTrue(replay.channel.timeout(old))
        replay.poll.promptTimedOut()
        XCTAssertEqual(replay.channel.receive(Array("\r".utf8), session: session), [])
        XCTAssertEqual(replay.channel.receive(Array("\n>".utf8), session: session), [.ignoredPrompt(.text("\r\n"))])
        XCTAssertEqual(replay.channel.draining, old)
        XCTAssertNil(replay.channel.begin("010C0D", session: session))
        let late = "7E806410C14420D38\r>"
        XCTAssertEqual(replay.channel.receive(Array(late.utf8), session: session), [.drained(old)])
        _ = replay.poll.resumeAfterDrain(at: replay.now)
        XCTAssertNil(replay.poll.telemetry.speed)
        XCTAssertNil(replay.poll.telemetry.rpm)
        _ = try replay.exchange(old.command, "7E806410C14420D16\r")
        XCTAssertEqual(replay.poll.telemetry.speed?.value, 22)
        XCTAssertEqual(replay.poll.telemetry.rpm?.value, 1296.5)
    }

    func testLatePromptMustDrainBeforeNextWrite() throws {
        var channel = ELMCommandChannel()
        channel.open(1)
        let a = try XCTUnwrap(channel.begin("010C0D", session: 1))
        XCTAssertTrue(channel.timeout(a))
        XCTAssertNil(channel.begin("ATSH 6F1", session: 1), "do not issue a write while the old prompt can still arrive")
        XCTAssertEqual(channel.receive(Array("7E806410C14420D38\r".utf8), session: 1), [])
        XCTAssertNil(channel.begin("ATZ", session: 1), "payload without its prompt has not drained")
        XCTAssertEqual(channel.receive([0x3E], session: 1), [.drained(a)])
        XCTAssertNotNil(channel.begin("ATZ", session: 1))
    }

    func testCancelledLoopCannotIssueOnReplacementSession() {
        var channel = ELMCommandChannel()
        channel.open(1)
        channel.close(1)
        channel.open(2)
        XCTAssertNil(channel.begin("010C0D", session: 1))
        XCTAssertNotNil(channel.begin("ATZ", session: 2))
    }

    func testPreviousLinkNotificationCannotCompleteNewCommand() throws {
        var channel = ELMCommandChannel()
        channel.open(1)
        channel.close(1)
        channel.open(2)
        let current = try XCTUnwrap(channel.begin("ATZ", session: 2))
        channel.close(1) // stale disconnect while the replacement link is already active
        let banner = "ELM327 v2.3\r"
        XCTAssertEqual(channel.receive(Array((banner + ">").utf8), session: 1), [])
        XCTAssertEqual(channel.receive(Array("OK>".utf8), session: 2), [.ignoredPrompt(.text("OK"))])
        XCTAssertEqual(channel.receive(Array((banner + ">").utf8), session: 2), [.reply(current, .text(banner))])
    }

    func testFourAnsweredButUndecodablePollsAreNotBLELoss() throws {
        var replay = PollReplay()
        try replay.initialize()
        let valid = "7E8 06 41 0C 14 42 0D 38\r\n7E906410C14580D3B\r"
        let healthy = try replay.exchange("010C0D", valid)
        try replay.gearRound("618F10562DA2E0803\r")
        XCTAssertTrue(healthy.detail.contains("ECU 7E8"))
        XCTAssertEqual(replay.poll.telemetry.speed?.value, 56)
        XCTAssertEqual(replay.poll.telemetry.rpm?.value, 1296.5)

        let misses = [("NO DATA\r", "NO DATA"), ("?\r", "adapter ?"),
                      ("7E803410D38\r", "no matching payload"), ("SEARCHING...\r", "SEARCHING...")]
        for (i, miss) in misses.enumerated() {
            let report = try replay.exchange("010C0D", miss.0)
            XCTAssertTrue(report.status?.contains("BLE 已连接") == true)
            XCTAssertTrue(report.detail.contains(miss.1))
            XCTAssertNil(replay.poll.telemetry.speed)
            XCTAssertNil(replay.poll.telemetry.rpm)
            if i == 3 { // scheduler still services gear during ECU backoff
                try replay.gearRound("618F10562DA2E0803\r")
            }
        }
        _ = try replay.exchange("010C0D", valid)
        XCTAssertEqual(replay.poll.telemetry.speed?.value, 56)
        XCTAssertEqual(replay.poll.telemetry.rpm?.value, 1296.5)
        XCTAssertEqual(replay.poll.telemetry.epoch, 1, "fresh values recover on the same BLE session")
    }

    func testColdLinkReadsMode01BeforeStartingOptionalGear() throws {
        var replay = PollReplay()
        try replay.initialize()
        try replay.readMode01()
        XCTAssertEqual(replay.poll.telemetry.speed?.value, 56)
        XCTAssertEqual(replay.poll.telemetry.rpm?.value, 1296.5)
        XCTAssertNil(replay.poll.telemetry.gear)
    }

    func testUnrecoverableGearRestoreAllowsMode01AcrossReconnects() throws {
        var gearRecovery: OBDPollState.GearRecovery = .available
        var previousRestore: ELMCommandChannel.Ticket?
        var reconnectAt = 10.0
        for session: UInt64 in 1...3 {
            var replay = PollReplay(now: reconnectAt, session: session, gearRecovery: gearRecovery)
            try replay.initialize()
            let readyAt = replay.now
            let first = try replay.write("010C0D")
            if let previousRestore {
                XCTAssertFalse(replay.channel.timeout(previousRestore))
                XCTAssertEqual(replay.channel.receive(Array("OK\r>".utf8), session: previousRestore.session), [])
            }
            _ = try replay.deliver("7E806410C14420D16\r", to: first, after: 0.05)
            XCTAssertEqual(replay.poll.telemetry.speed?.value, 22)
            XCTAssertEqual(replay.poll.telemetry.rpm?.value, 1296.5)
            XCTAssertEqual(replay.poll.telemetry.epoch, session)
            XCTAssertNil(replay.poll.telemetry.gear)

            if session == 3 {
                for elapsed in [1.0, 10, 30, 60] {
                    replay.now = readyAt + elapsed
                    try replay.readMode01()
                    XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).speedKph, 56)
                    XCTAssertNil(replay.poll.telemetry.gear)
                }
                break
            }
            if session == 2 {
                while replay.now < readyAt + 9.5 { try replay.readMode01() }
                replay.now = readyAt + 10.01
            }
            _ = try replay.readGear("618F10562DA2E0803\r")
            _ = try replay.exchange("ATCEA", "OK\r")
            _ = try replay.exchange("ATFCSM0", "OK\r")
            let restore = try replay.write("ATCRA")
            replay.now += 0.3
            XCTAssertEqual(replay.channel.receive(Array("\r>".utf8), session: session), [.ignoredPrompt(.text("\r"))])
            replay.now += 0.7
            XCTAssertTrue(replay.channel.timeout(restore))
            replay.poll.promptTimedOut()
            XCTAssertNil(replay.poll.telemetry.gear)
            // The transport retires the link at its fixed 3 s drain deadline.
            // A blank notification before that deadline cannot yield a write.
            replay.now += 2.9
            XCTAssertEqual(replay.channel.receive(Array("\n>".utf8), session: session), [.ignoredPrompt(.text("\n"))])
            XCTAssertNil(replay.channel.begin("010C0D", session: session))
            replay.now += 0.1
            XCTAssertEqual(replay.channel.draining, restore)
            gearRecovery = replay.poll.gearRecoveryAfterLostPrompt(replay.gearRecovery)
            XCTAssertEqual(gearRecovery, session == 1 ? .cooldown : .suspended)
            replay.channel.close(session)
            previousRestore = restore
            reconnectAt = replay.now + 20
        }
    }

    func testGearReplyRequiresKnownCANSourceRegardlessOfFrameOrder() throws {
        let wrong = "619F10562DA2E0303\r"
        let trusted = "618F10562DA2E0803\r"
        let invalid = "618F10562DA2EFF03\r"
        let cases: [(String, Gear?)] = [(wrong, nil), (wrong + invalid, nil), (wrong + trusted, .forward(6)), (trusted + wrong, .forward(6))]
        for (response, expected) in cases {
            var replay = PollReplay()
            try replay.initialize()
            try replay.readMode01()
            try replay.gearRound(response)
            XCTAssertEqual(replay.poll.telemetry.gear?.value, expected, "response: \(response.debugDescription)")
        }
    }

    func testGearUnavailableIsNotInferredAndSpeedHeaderIsRestored() throws {
        var replay = PollReplay()
        try replay.initialize()
        try replay.readMode01()
        let report = try replay.gearRound("618F1037F2231\r")
        XCTAssertTrue(report.detail.contains("NRC=31"))
        XCTAssertNil(replay.poll.telemetry.gear)
        _ = try replay.exchange("010C0D", "7E806410C14420D38\r")
        XCTAssertEqual(replay.poll.telemetry.speed?.value, 56)
    }

    func testLoggedDA2ERoundReadsGearThenReturnsToFunctionalMode01() throws {
        // Dec 1: the ELM supplied the 0x18 address and the 618 response carried D6.
        // Dec 3: the same bare DID command without that address returned NO DATA.
        var replay = PollReplay()
        var adapter = GearFilterAdapter(restoreSupported: true, addressedFilterSupported: true)
        var round: [String] = []
        while round.count < 40 {
            let command = try adapter.step(&replay)
            round.append(command)
            if adapter.gearReads > 0 && command == "010C0D" { break }
        }
        let first = try XCTUnwrap(round.firstIndex(of: "ATSH 6F1"))
        XCTAssertEqual(Array(round[first...]), ["ATSH 6F1", "ATCEA 18", "ATFCSH 6F1", "ATFCSD 300000", "ATFCSM1", "ATCRA 618", "22DA2E", "ATCEA", "ATFCSM0", "ATCRA", "ATSH 7DF", "010C0D"])
        let readings = replay.poll.telemetry.resolve(at: replay.now)
        XCTAssertEqual(readings.gear, .forward(6))
        XCTAssertEqual(readings.speedKph, 56)
    }

    func testRejectedTargetAddressSkipsDIDAndRestoresSpeed() throws {
        var replay = PollReplay()
        try replay.initialize()
        try replay.readMode01()
        _ = try replay.exchange("ATSH 6F1", "OK\r")
        _ = try replay.exchange("ATCEA 18", "?\r")
        try replay.restoreGear() // no DID may be sent without the setup ACK
        try replay.readMode01()
        XCTAssertNil(replay.poll.telemetry.gear)
        XCTAssertEqual(replay.poll.telemetry.speed?.value, 56)
    }

    func testRejectedAddressClearResetsBeforeAnyMode01Read() throws {
        var replay = PollReplay()
        try replay.initialize()
        try replay.readMode01()
        _ = try replay.readGear("618F10562DA2E0803\r")
        _ = try replay.exchange("ATCEA", "?\r")
        XCTAssertNil(replay.poll.telemetry.gear)
        try replay.initialize() // ATZ, not 010C0D in the old addressed context
        try replay.readMode01()
        XCTAssertEqual(replay.poll.telemetry.speed?.value, 56)
    }

    func testRejectedGearFilterRestoreLeavesMode01ReadableAndGearCanRecover() throws {
        for acceptsGearFilter in [false, true] {
            var replay = PollReplay()
            var adapter = GearFilterAdapter(addressedFilterSupported: acceptsGearFilter)
            let unavailableUntil = replay.now + 26
            var recoveredMode01Replies = 0
            while replay.now < unavailableUntil {
                let command = try adapter.step(&replay)
                if command == "010C0D", adapter.resets == 2 { recoveredMode01Replies += 1 }
                if recoveredMode01Replies > 0 {
                    let hud = replay.poll.telemetry.resolve(at: replay.now)
                    XCTAssertEqual(hud.speedKph, 56)
                    XCTAssertEqual(hud.rpm, 1296.5)
                    XCTAssertEqual(hud.gear, .unknown)
                }
            }
            let initialGearReads = acceptsGearFilter ? 1 : 0
            XCTAssertEqual(adapter.resets, 2, "boot and one reset to restore functional settings")
            XCTAssertEqual(adapter.gearReads, initialGearReads, "do not reapply the gear filter while its restore is rejected")
            XCTAssertGreaterThan(recoveredMode01Replies, 100, "gear failures must leave enough time for fresh speed and RPM")
            XCTAssertGreaterThanOrEqual(adapter.restoreRejections.count, 3, "retry gear periodically on the same link")
            for (earlier, later) in zip(adapter.restoreRejections, adapter.restoreRejections.dropFirst()) {
                XCTAssertGreaterThanOrEqual(later - earlier, 10, "back off when the adapter rejects gear recovery")
            }

            adapter.restoreSupported = true
            adapter.addressedFilterSupported = true
            let recoveryDeadline = replay.now + 12
            var readMode01AfterGear = false
            while replay.now < recoveryDeadline {
                let command = try adapter.step(&replay)
                if command == "010C0D", replay.poll.telemetry.gear != nil {
                    readMode01AfterGear = true
                    break
                }
            }
            XCTAssertTrue(readMode01AfterGear)
            XCTAssertEqual(replay.poll.telemetry.gear?.value, .forward(6))
            XCTAssertEqual(adapter.gearReads, initialGearReads + 1)
            XCTAssertEqual(adapter.resets, 2, "a restored adapter should recover without restarting the link or ELM")
            XCTAssertEqual(replay.poll.telemetry.epoch, 1)
            XCTAssertEqual(replay.poll.telemetry.speed?.value, 56)
            XCTAssertEqual(replay.poll.telemetry.rpm?.value, 1296.5)
        }
    }

    func testLateGearFilterAcknowledgementStillRequiresFunctionalReinitialization() throws {
        var replay = PollReplay()
        try replay.initialize()
        try replay.readMode01()
        _ = try replay.readGear("618F10562DA2E0803\r")
        _ = try replay.exchange("ATCEA", "OK\r")
        _ = try replay.exchange("ATFCSM0", "OK\r")
        let restore = try replay.write("ATCRA")
        replay.now += 1
        XCTAssertTrue(replay.channel.timeout(restore))
        replay.poll.promptTimedOut()
        XCTAssertNil(replay.poll.telemetry.gear)
        XCTAssertNil(replay.channel.begin("010C0D", session: 1))
        XCTAssertEqual(replay.channel.receive(Array("OK\r>".utf8), session: 1), [.drained(restore)])
        _ = replay.poll.resumeAfterDrain(at: replay.now)

        try replay.initialize(functionalHeaderReply: "?\r")
        try replay.initialize()
        _ = try replay.exchange("010C0D", "7E806410C14420D38\r")
        XCTAssertEqual(replay.poll.telemetry.speed?.value, 56)
        XCTAssertEqual(replay.poll.telemetry.rpm?.value, 1296.5)
        XCTAssertNil(replay.poll.telemetry.gear)
    }

    func testIndependentFourDeadlineScheduleDecodesAllValidReplies() throws {
        var replay = PollReplay(now: 60)
        var tickets: [String: ELMCommandChannel.Ticket] = [:]
        for command in ["ATZ", "ATE0", "ATL0", "ATH1", "ATSP0", "ATM0", "ATS0", "ATAT1", "ATAL", "ATST64", "0100", "ATSH 7DF"] {
            let ticket = try replay.write(command)
            tickets[command] = ticket
            let text = command == "ATZ" ? "ELM327 replay\r" : (command == "0100" ? "NO DATA\r" : "OK\r")
            _ = try replay.deliver(text, to: ticket, after: 0.05)
        }
        _ = try replay.exchange("010C0D", "7E806410C14420D38\r", after: 0.05)
        for command in ["ATSH 6F1", "ATCEA 18", "ATFCSH 6F1", "ATFCSD 300000", "ATFCSM1", "ATCRA 618", "22DA2E", "ATCEA", "ATFCSM0", "ATCRA", "ATSH 7DF"] {
            let ticket = try replay.write(command)
            // Split the same time budget across address setup/clear to retain the absolute deadline trace below.
            let delay = ["ATSH 6F1", "ATCEA 18", "ATCEA", "ATFCSM0"].contains(command) ? 0.02 : 0.04
            _ = try replay.deliver(command == "22DA2E" ? "618F10562DA2E0803\r" : "OK\r", to: ticket, after: delay)
        }
        XCTAssertEqual(replay.poll.telemetry.gear?.value, .forward(6))
        XCTAssertEqual(replay.poll.telemetry.gear?.time ?? -1, 60.890, accuracy: 0.0001)

        // Original absolute deadline/notification pairs from the independent f4488ed
        // replay; retained after fixing the deadline identity and on-wire drain.
        for (oldCommand, deadline, notification) in [("ATE0", 61.050, 61.070), ("ATH1", 61.150, 61.170),
                                                       ("ATM0", 61.250, 61.270), ("ATAT1", 61.350, 61.370)] {
            let current = try replay.write("010C0D")
            let tx = replay.now
            XCTAssertLessThan(tx, deadline)
            XCTAssertLessThan(notification, tx + 1.5)
            replay.now = deadline
            XCTAssertFalse(replay.channel.timeout(try XCTUnwrap(tickets[oldCommand])))
            _ = try replay.deliver("7E806410C14420D38\r", to: current, after: notification - deadline)
            XCTAssertEqual(replay.poll.telemetry.speed?.value, 56)
            XCTAssertEqual(replay.poll.telemetry.rpm?.value, 1296.5)
            XCTAssertEqual(replay.poll.telemetry.epoch, 1)
        }
    }

    func testLateMode01ReplyIsDiscardedAndSameLinkResumesWithGearIntact() throws {
        var replay = PollReplay()
        try replay.initialize()
        try replay.readMode01()
        try replay.gearRound("618F10562DA2E0803\r")
        _ = try replay.exchange("010C0D", "7E806410C14420D38\r")
        let late = try replay.write("010C0D")
        replay.now += 1.5
        XCTAssertTrue(replay.channel.timeout(late))
        replay.poll.promptTimedOut()
        XCTAssertNil(replay.poll.telemetry.speed)
        XCTAssertNil(replay.poll.telemetry.rpm)
        XCTAssertEqual(replay.poll.telemetry.gear?.value, .forward(6))
        XCTAssertEqual(replay.poll.gearRecoveryAfterLostPrompt(.available), .available)
        XCTAssertEqual(replay.channel.receive(Array("7E806410C14420D38\r>".utf8), session: 1), [.drained(late)])
        let report = replay.poll.resumeAfterDrain(at: replay.now)
        XCTAssertTrue(report.detail.contains("reply after deadline, discarded"))
        XCTAssertNil(replay.poll.telemetry.speed)
        _ = try replay.exchange("010C0D", "7E806410C14420D38\r")
        XCTAssertEqual(replay.poll.telemetry.speed?.value, 56)
        XCTAssertEqual(replay.poll.telemetry.epoch, 1)
    }

    func testPromptAfterOverflowRemainsAValidTransportBoundary() throws {
        var channel = ELMCommandChannel()
        channel.open(1)
        let ticket = try XCTUnwrap(channel.begin("010C0D", session: 1))
        XCTAssertEqual(channel.receive(Array(repeating: 0x41, count: 17_000), session: 1), [])
        XCTAssertEqual(channel.receive([0x3E], session: 1), [.reply(ticket, .malformed("ELM frame overflow"))])
        XCTAssertNotNil(channel.begin("010C0D", session: 1))
    }

    func testSlowGearRoundRestoresMode01AndBacksOffWithoutChangingTTL() throws {
        var replay = PollReplay()
        try replay.initialize()
        try replay.readMode01()
        let speedTime = try XCTUnwrap(replay.poll.telemetry.speed?.time)
        _ = try replay.readGear("618F10562DA2E0803\r", after: 0.2)
        let restore = try replay.restoreGear(after: 0.2)
        XCTAssertTrue(restore.gearRestored)
        XCTAssertEqual(replay.now - speedTime, 2.2, accuracy: 0.0001)
        XCTAssertNil(replay.poll.telemetry.resolve(at: replay.now).speedKph)
        XCTAssertNil(replay.poll.telemetry.resolve(at: replay.now).rpm)

        let gearRetryAt = replay.now + 10
        while replay.now < gearRetryAt - 0.2 {
            try replay.readMode01()
            XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).speedKph, 56)
        }
        replay.now = gearRetryAt + 0.01
        try replay.gearRound("618F10562DA2E0803\r")
        XCTAssertEqual(replay.poll.telemetry.gear?.value, .forward(6))
    }

    func testSingleGearMissKeepsOriginalTimestampAndRecoversBeforeExpiry() throws {
        var replay = PollReplay()
        let d6 = try replay.establishD6AndReachNextPoll()
        try replay.gearRound("NO DATA\r")
        XCTAssertEqual(replay.poll.telemetry.gear?.time, d6)
        XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).gear, .forward(6))
        try replay.readMode01()  // functional speed first; no back-to-back diagnostic rounds
        try replay.gearRound("618F10562DA2E0101\r")
        XCTAssertLessThan(replay.now - d6, OBDPollState.liveGearTTL)
        XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).gear, .reverse)
    }

    func testRepeatedNoDataCannotRenewGearOrScheduleFurtherFastRetries() throws {
        var replay = PollReplay()
        let d6 = try replay.establishD6AndReachNextPoll()
        try replay.gearRound("NO DATA\r")
        try replay.readMode01()
        try replay.gearRound("NO DATA\r")
        let missedAt = replay.now
        XCTAssertEqual(replay.poll.telemetry.gear?.time, d6)
        XCTAssertEqual(replay.poll.telemetry.resolve(at: d6 + 3.99).gear, .forward(6))
        XCTAssertEqual(replay.poll.telemetry.resolve(at: d6 + 4.01).gear, .unknown)
        while replay.now < missedAt + 9.8 { try replay.readMode01() }
        XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).gear, .unknown)
        XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).speedKph, 56)
    }

    func testNoFastGearRecheckIfSpeedIsMissingOrRoundWasSlow() throws {
        for slowRestore in [false, true] {
            var replay = PollReplay()
            _ = try replay.establishD6AndReachNextPoll()
            _ = try replay.readGear("NO DATA\r")
            try replay.restoreGear(after: slowRestore ? 0.35 : 0.01)
            if slowRestore { try replay.readMode01() }
            else { _ = try replay.exchange("010C0D", "NO DATA\r") }
            let restored = replay.now
            while replay.now < restored + 8.5 { try replay.readMode01() }
            XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).gear, .unknown)
        }
    }

    func testDefinitiveInvalidGearOrResetCannotReuseLastGoodGear() throws {
        for reply in ["618F10562DA2EFF03\r", "619F10562DA2E0803\r", "618F1037F2231\r"] {
            var replay = PollReplay()
            _ = try replay.establishD6AndReachNextPoll()
            try replay.gearRound(reply)
            XCTAssertNil(replay.poll.telemetry.gear)
        }
        var replay = PollReplay()
        _ = try replay.establishD6AndReachNextPoll()
        try replay.gearRound("NO DATA\r")
        replay.poll.clearReadings()
        try replay.readMode01()
        try replay.readMode01() // no pending fast retry across clearReadings
        XCTAssertNil(replay.poll.telemetry.gear)
    }

    func testLiveGearSurvivesHealthyPollIntervalButExpires() {
        let t = Telemetry(epoch: 3, origin: .live, gear: Reading(.forward(6), time: 10, epoch: 3, origin: .live))
        XCTAssertEqual(t.resolve(at: 12.6).gearText, "D6", "refresh cadence is approximately 2.5s, not 1s")
        XCTAssertEqual(t.resolve(at: 14.1).gearText, "-")
    }
}

struct PollReplay {
    var poll: OBDPollState
    var channel = ELMCommandChannel()
    var now: Double
    let session: UInt64
    var gearRecovery: OBDPollState.GearRecovery

    init(now: Double = 10.0, session: UInt64 = 1, gearRecovery: OBDPollState.GearRecovery = .available) {
        self.now = now
        self.session = session
        self.gearRecovery = gearRecovery
        poll = OBDPollState(epoch: session)
        channel.open(session)
    }

    mutating func initialize(functionalHeaderReply: String = "OK\r", supportPage0Reply: String = "NO DATA\r") throws {
        _ = try exchange("ATZ", "ELM327 v2.3\r")
        for at in ["ATE0", "ATL0", "ATH1", "ATSP0", "ATM0", "ATS0", "ATAT1", "ATAL", "ATST64"] {
            _ = try exchange(at, "OK\r")
        }
        _ = try exchange("0100", supportPage0Reply)
        _ = try exchange("ATSH 7DF", functionalHeaderReply)
    }

    @discardableResult
    mutating func readMode01(file: StaticString = #filePath, line: UInt = #line) throws -> OBDPollState.Report {
        try exchange("010C0D", "7E806410C14420D38\r", file: file, line: line)
    }

    mutating func establishD6AndReachNextPoll() throws -> Double {
        try initialize()
        try readMode01()
        try gearRound("618F10562DA2E0803\r")
        let time = try XCTUnwrap(poll.telemetry.gear?.time)
        now = time + 2.25
        try readMode01()
        now = time + 2.5
        return time
    }

    mutating func readGear(_ text: String, after delay: Double = 0.01) throws -> OBDPollState.Report {
        for at in ["ATSH 6F1", "ATCEA 18", "ATFCSH 6F1", "ATFCSD 300000", "ATFCSM1", "ATCRA 618"] {
            _ = try exchange(at, "OK\r", after: delay)
        }
        return try exchange("22DA2E", text, after: delay)
    }

    @discardableResult
    mutating func restoreGear(after delay: Double = 0.01) throws -> OBDPollState.Report {
        _ = try exchange("ATCEA", "OK\r", after: delay)
        _ = try exchange("ATFCSM0", "OK\r", after: delay)
        _ = try exchange("ATCRA", "OK\r", after: delay)
        return try exchange("ATSH 7DF", "OK\r", after: delay)
    }

    @discardableResult
    mutating func gearRound(_ text: String, after delay: Double = 0.01) throws -> OBDPollState.Report {
        let report = try readGear(text, after: delay)
        try restoreGear(after: delay)
        return report
    }

    mutating func exchange(_ expected: String, _ text: String, after delay: Double = 0.01,
                           file: StaticString = #filePath, line: UInt = #line) throws -> OBDPollState.Report {
        let ticket = try write(expected, file: file, line: line)
        return try deliver(text, to: ticket, after: delay, file: file, line: line)
    }

    mutating func write(_ expected: String, file: StaticString = #filePath, line: UInt = #line) throws -> ELMCommandChannel.Ticket {
        let ticket = try writeNext(file: file, line: line)
        XCTAssertEqual(ticket.command, expected, file: file, line: line)
        return ticket
    }

    mutating func writeNext(file: StaticString = #filePath, line: UInt = #line) throws -> ELMCommandChannel.Ticket {
        var work = poll.next(at: now, gearRecovery: gearRecovery)
        if case let .wait(until) = work {
            XCTAssertGreaterThan(until, now, file: file, line: line)
            now = until
            work = poll.next(at: now, gearRecovery: gearRecovery)
        }
        guard case let .write(query) = work else {
            XCTFail("expected a scheduled OBD query, got \(work)", file: file, line: line)
            throw ReplayError.noQuery
        }
        return try XCTUnwrap(channel.begin(query.command, session: session), file: file, line: line)
    }

    mutating func deliver(_ text: String, to ticket: ELMCommandChannel.Ticket, after delay: Double,
                          file: StaticString = #filePath, line: UInt = #line) throws -> OBDPollState.Report {
        XCTAssertEqual(channel.receive(Array(text.utf8), session: session), [], file: file, line: line)
        let result = channel.receive([0x3E], session: session)
        XCTAssertEqual(result, [.reply(ticket, .text(text))], file: file, line: line)
        now += delay
        guard case let .reply(actualTicket, payload)? = result.first, actualTicket == ticket else { throw ReplayError.noQuery }
        let report = poll.reply(payload, at: now)
        if report.gearRestored { gearRecovery = .available }
        return report
    }

    enum ReplayError: Error { case noQuery }
}

/// The adapter accepts a gear receive address even when it rejects restoring
/// automatic receive. A reset clears the adapter's volatile CAN settings.
private struct GearFilterAdapter {
    var restoreSupported = false
    var addressedFilterSupported: Bool
    private(set) var resets = 0
    private(set) var gearReads = 0
    private(set) var restoreRejections: [Double] = []
    private var header: String?
    private var headersEnabled = false
    private var autoProtocol = false
    private var gearReceiveFilter = false
    private var manualFlowControl = false
    private var extendedAddress18 = false

    mutating func step(_ replay: inout PollReplay, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let ticket = try replay.writeNext(file: file, line: line)
        var delay = 0.05
        var text = "OK\r"
        switch ticket.command {
        case "ATZ":
            resets += 1
            header = nil
            headersEnabled = false
            autoProtocol = false
            gearReceiveFilter = false
            manualFlowControl = false
            extendedAddress18 = false
            delay = 1
            text = "ELM327 replay\r"
        case "ATH1": headersEnabled = true
        case "ATSP0": autoProtocol = true
        case "ATSH 7DF": header = "7DF"
        case "ATSH 6F1": header = "6F1"
        case "ATCEA 18": extendedAddress18 = true
        case "ATCEA": extendedAddress18 = false
        case "ATFCSM1": manualFlowControl = true
        case "ATFCSM0": manualFlowControl = false
        case "ATCRA 618":
            if addressedFilterSupported { gearReceiveFilter = true } else { text = "?\r" }
        case "ATCRA":
            if restoreSupported {
                gearReceiveFilter = false
            } else {
                text = "?\r"
                restoreRejections.append(replay.now + delay)
            }
        case "0100", "010C0D":
            XCTAssertTrue(headersEnabled && autoProtocol, file: file, line: line)
            XCTAssertFalse(gearReceiveFilter || manualFlowControl || extendedAddress18, "Mode01 requires restored CAN settings", file: file, line: line)
            if ticket.command == "0100" {
                XCTAssertNil(header, "the capability probe uses the reset protocol's default header", file: file, line: line)
                delay = 0.8
                text = "NO DATA\r"
            } else {
                XCTAssertEqual(header, "7DF", file: file, line: line)
                text = "7E806410C14420D38\r"
            }
        case "22DA2E":
            XCTAssertEqual(header, "6F1", file: file, line: line)
            XCTAssertTrue(gearReceiveFilter && manualFlowControl, file: file, line: line)
            gearReads += 1
            text = extendedAddress18 ? "618F10562DA2E0803\r" : "NO DATA\r"
        case "ATE0", "ATL0", "ATM0", "ATS0", "ATAT1", "ATAL", "ATST64", "ATFCSH 6F1", "ATFCSD 300000":
            break
        default:
            XCTFail("unexpected command \(ticket.command)", file: file, line: line)
            throw PollReplay.ReplayError.noQuery
        }
        _ = try replay.deliver(text, to: ticket, after: delay, file: file, line: line)
        return ticket.command
    }
}
