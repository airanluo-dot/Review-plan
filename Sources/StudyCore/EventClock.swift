import Foundation

/// Strict civil components, independent of the current calendar, locale, DST and time zone.
/// Keep the fractional part separate from Foundation formatters, which may truncate to milliseconds.
package enum EventClock {
    package static func valid(_ value: Date) -> Bool {
        value.timeIntervalSince1970.isFinite
            && (-62_135_596_800..<253_402_300_800).contains(value.timeIntervalSince1970)
    }

    package static func parse(_ text: String) -> Date? {
        guard (10...35).contains(text.utf8.count) else { return nil }
        let bytes = Array(text.utf8)
        func integer(_ start: Int, _ count: Int) -> Int? {
            guard start + count <= bytes.count else { return nil }
            var number = 0
            for byte in bytes[start..<(start + count)] {
                guard (48...57).contains(byte) else { return nil }
                number = number * 10 + Int(byte - 48)
            }
            return number
        }
        guard bytes[4] == 45, bytes[7] == 45, let year = integer(0, 4), year > 0,
            let month = integer(5, 2), (1...12).contains(month), let day = integer(8, 2)
        else { return nil }
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let ceilings = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...ceilings[month - 1]).contains(day) else { return nil }

        // Count complete Gregorian years and days since 0001-01-01 without a historical calendar cutover.
        let prior = year - 1
        let days =
            prior * 365 + prior / 4 - prior / 100 + prior / 400 + ceilings.prefix(month - 1).reduce(0, +) + day - 1
        var seconds = (days - 730_485) * 86_400  // 0001-01-01 to Foundation's 2001-01-01
        var fraction = 0.0
        if bytes.count != 10 {
            guard bytes.count >= 20, [84, 116].contains(bytes[10]), bytes[13] == 58, bytes[16] == 58,
                let hour = integer(11, 2), hour < 24, let minute = integer(14, 2), minute < 60,
                let second = integer(17, 2), second < 60
            else { return nil }
            seconds += hour * 3600 + minute * 60 + second
            var i = 19
            if bytes[i] == 46 {
                i += 1
                let start = i
                while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 }
                guard (1...9).contains(i - start), let numerator = integer(start, i - start) else { return nil }
                fraction = Double(numerator) / pow(10.0, Double(i - start))
            }
            if i + 6 == bytes.count, bytes[i] == 43 || bytes[i] == 45 {
                guard bytes[i + 3] == 58, let hours = integer(i + 1, 2), hours < 24,
                    let minutes = integer(i + 4, 2), minutes < 60
                else { return nil }
                seconds -= (bytes[i] == 43 ? 1 : -1) * (hours * 3600 + minutes * 60)
            } else if !(i + 1 == bytes.count && [90, 122].contains(bytes[i])) {
                return nil
            }
        }
        let date = Date(timeIntervalSinceReferenceDate: Double(seconds) + fraction)
        return valid(date) ? date : nil
    }
}
