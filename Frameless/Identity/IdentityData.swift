import Foundation

/// A day without time or time zone, as printed on the card.
nonisolated struct CalendarDate: Codable, Sendable, Equatable, Comparable {
    var year: Int
    var month: Int
    var day: Int

    /// Plausible date (month 1…12, day 1…31).
    var isValid: Bool { (1...12).contains(month) && (1...31).contains(day) && year > 1900 }

    static func today() -> CalendarDate {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
        return CalendarDate(year: parts.year ?? 2000, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// "YYYY-MM-DD".
    init?(iso: String) {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
        guard isValid else { return nil }
    }

    init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

/// The holder's details read from the ID card. Personal data: never logged, saved only on this phone.
nonisolated struct IdentityData: Codable, Sendable, Equatable {
    enum Source: String, Codable, Sendable {
        /// The card's machine-readable zone (back).
        case mrz
        /// Claude reading the photos, when the MRZ couldn't be read with every check digit right.
        case claude
    }

    var surname: String
    var givenNames: String
    var documentNumber: String
    var birthDate: CalendarDate?
    /// "M", "F" or "" (unspecified).
    var sex: String
    /// ICAO code, e.g. "ITA".
    var nationality: String
    var expiryDate: CalendarDate?
    var source: Source
    /// true = read from the MRZ with all four check digits right.
    var verified: Bool

    func isExpired(today: CalendarDate = .today()) -> Bool {
        expiryDate.map { $0 < today } ?? false
    }

    /// Enough to ask the person to confirm it.
    var isUsable: Bool {
        !surname.isEmpty && !documentNumber.isEmpty && birthDate != nil
    }
}
