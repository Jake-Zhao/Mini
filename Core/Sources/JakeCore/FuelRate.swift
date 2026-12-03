enum FuelRate {
    // Conservative limits for this cockpit, independent of the PID's wider wire range.
    private static let validRates = 0.0...100.0 // L/h
    private static let validConsumption = 0.0...200.0 // L/100 km

    static func decode(from frames: [ELMFrameParser.Frame]) -> Double? {
        let replies = frames.map(\.payload).filter { $0.starts(with: [0x41, 0x5E]) }
        guard let bytes = replies.first, bytes.count == 4,
              replies.allSatisfy({ $0 == bytes }) else { return nil }
        let raw = (Int(bytes[2]) << 8) | Int(bytes[3])
        let rate = Double(raw) * 0.05
        return validRates.contains(rate) ? rate : nil
    }

    static func allowsSpeed(_ kph: Double) -> Bool { (10.0...255.0).contains(kph) }

    static func litersPer100Km(rate: Double, speedKph: Double) -> Double? {
        guard validRates.contains(rate), allowsSpeed(speedKph) else { return nil }
        let consumption = rate * 100 / speedKph
        return validConsumption.contains(consumption) ? consumption : nil
    }
}
