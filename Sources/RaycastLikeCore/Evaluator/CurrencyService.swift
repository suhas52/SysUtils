import Foundation

/// Provides currency exchange rate lookups backed by SQLite cache + bundled fallback rates,
/// with silent background refreshes from a keyless public exchange-rate endpoint.
public final class CurrencyService: @unchecked Sendable {
    private static let refreshInterval: TimeInterval = 12 * 60 * 60
    private static let endpointURL = URL(string: "https://open.er-api.com/v6/latest/USD")!

    private let database: DatabaseManager?
    private let lock = NSLock()
    private var ratesPerUSD: [String: Double]
    private var lastUpdatedAt: Date?
    private var isRefreshing = false

    /// Fallback rates per 1 USD so conversions work immediately offline on first launch.
    private static let fallbackRates: [String: Double] = [
        "USD": 1.0,
        "EUR": 0.92,
        "GBP": 0.79,
        "JPY": 154.0,
        "INR": 84.5,
        "CAD": 1.40,
        "AUD": 1.54,
        "CHF": 0.88,
        "CNY": 7.25,
        "HKD": 7.78,
        "SGD": 1.34,
        "KRW": 1400.0,
        "NZD": 1.69,
        "SEK": 10.9,
        "NOK": 11.0,
        "DKK": 6.86,
        "MXN": 20.3,
        "BRL": 5.8,
        "AED": 3.6725,
        "SAR": 3.75,
        "THB": 34.5,
        "TWD": 32.4,
        "PLN": 4.05,
        "TRY": 34.5,
        "ZAR": 18.1
    ]

    private static let symbolToCode: [String: String] = [
        "$": "USD",
        "us$": "USD",
        "€": "EUR",
        "£": "GBP",
        "¥": "JPY",
        "₹": "INR",
        "₩": "KRW",
        "rs": "INR",
        "inr": "INR",
        "usd": "USD",
        "eur": "EUR",
        "euro": "EUR",
        "euros": "EUR",
        "gbp": "GBP",
        "jpy": "JPY",
        "yen": "JPY",
        "cad": "CAD",
        "aud": "AUD",
        "chf": "CHF",
        "cny": "CNY",
        "rmb": "CNY",
        "hkd": "HKD",
        "sgd": "SGD",
        "krw": "KRW",
        "nzd": "NZD",
        "sek": "SEK",
        "nok": "NOK",
        "dkk": "DKK",
        "mxn": "MXN",
        "brl": "BRL",
        "aed": "AED",
        "sar": "SAR",
        "thb": "THB",
        "twd": "TWD",
        "pln": "PLN",
        "try": "TRY",
        "zar": "ZAR"
    ]

    public init(database: DatabaseManager? = nil) {
        self.database = database
        self.ratesPerUSD = Self.fallbackRates

        if let database, let cached = try? database.fetchCurrencyRates(), !cached.isEmpty {
            var merged = Self.fallbackRates
            var newest: Date?
            for (code, record) in cached {
                merged[code] = record.ratePerUSD
                if newest == nil || record.updatedAt > newest! {
                    newest = record.updatedAt
                }
            }
            self.ratesPerUSD = merged
            self.lastUpdatedAt = newest
        }
    }

    /// Resolves a token or currency symbol (e.g. `"$"`, `"usd"`, `"yen"`) to an uppercase ISO code
    /// if a rate is available.
    public func resolveCurrencyCode(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let code: String
        if let mapped = Self.symbolToCode[key] {
            code = mapped
        } else if key.count == 3, key.allSatisfy(\.isLetter) {
            code = key.uppercased()
        } else {
            return nil
        }

        lock.lock()
        let exists = ratesPerUSD[code] != nil
        lock.unlock()
        return exists ? code : nil
    }

    /// Suggests a default target currency when the user enters e.g. `100 usd` or `5000 jpy`.
    public func defaultTargetCurrency(for sourceCode: String) -> String {
        let localCurrency = Locale.current.currency?.identifier.uppercased()
        if sourceCode != "USD" {
            if let localCurrency, localCurrency != sourceCode, resolveCurrencyCode(localCurrency) != nil {
                return localCurrency
            }
            return "USD"
        }
        if let localCurrency, localCurrency != "USD", resolveCurrencyCode(localCurrency) != nil {
            return localCurrency
        }
        return "EUR"
    }

    /// Converts `amount` between two currency codes using cached USD-relative rates.
    public func convert(amount: Double, from sourceCode: String, to targetCode: String) -> (value: Double, rateDescription: String)? {
        lock.lock()
        let srcRate = ratesPerUSD[sourceCode]
        let dstRate = ratesPerUSD[targetCode]
        let updatedAt = lastUpdatedAt
        lock.unlock()

        guard let srcRate, let dstRate, srcRate > 0 else { return nil }
        let converted = (amount / srcRate) * dstRate
        let unitRate = dstRate / srcRate
        let rateStr = MathParser.formatNumber(unitRate, maxFractionDigits: 4, grouping: false)
        let freshness = updatedAt.map { Self.formatAge($0) } ?? "offline fallback rates"
        return (converted, "1 \(sourceCode) = \(rateStr) \(targetCode) (\(freshness))")
    }

    /// Triggers an asynchronous background fetch if cached rates are missing or stale.
    public func refreshIfNeeded() {
        lock.lock()
        let needsRefresh: Bool
        if isRefreshing {
            needsRefresh = false
        } else if let lastUpdatedAt {
            needsRefresh = Date().timeIntervalSince(lastUpdatedAt) > Self.refreshInterval
        } else {
            needsRefresh = true
        }
        if needsRefresh {
            isRefreshing = true
        }
        lock.unlock()

        guard needsRefresh else { return }

        var request = URLRequest(url: Self.endpointURL)
        request.timeoutInterval = 8

        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let self else { return }
            defer {
                self.lock.lock()
                self.isRefreshing = false
                self.lock.unlock()
            }

            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawRates = json["rates"] as? [String: Any] else {
                return
            }

            var parsed: [String: Double] = ["USD": 1.0]
            for (code, value) in rawRates {
                if let num = value as? Double, num > 0 {
                    parsed[code.uppercased()] = num
                } else if let num = value as? NSNumber, num.doubleValue > 0 {
                    parsed[code.uppercased()] = num.doubleValue
                }
            }
            guard parsed.count > 10 else { return }

            let now = Date()
            self.lock.lock()
            self.ratesPerUSD.merge(parsed) { _, new in new }
            self.lastUpdatedAt = now
            self.lock.unlock()

            try? self.database?.saveCurrencyRates(parsed, updatedAt: now)
        }.resume()
    }

    private static func formatAge(_ date: Date) -> String {
        let age = max(0, Date().timeIntervalSince(date))
        if age < 3600 {
            return "rates <1h old"
        } else if age < 86_400 {
            return "rates \(Int(age / 3600))h old"
        } else {
            return "rates \(Int(age / 86_400))d old"
        }
    }
}
