import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct AlibabaTokenPlanCookieHeaders {
    private static let cachedAPIHeaderName = "__codexbar_alibaba_token_plan_api"
    private static let cachedDashboardHeaderName = "__codexbar_alibaba_token_plan_dashboard"
    private static let cachedRateLimitHeaderName = "__codexbar_alibaba_token_plan_rate_limit"
    private static let missingCachedHeaderValue = "-"

    let apiCookieHeader: String
    let dashboardCookieHeader: String
    let rateLimitCookieHeader: String?

    init(apiCookieHeader: String, dashboardCookieHeader: String, rateLimitCookieHeader: String?) {
        self.apiCookieHeader = apiCookieHeader
        self.dashboardCookieHeader = dashboardCookieHeader
        self.rateLimitCookieHeader = rateLimitCookieHeader
    }

    init?(singleHeader raw: String?) {
        guard let normalized = CookieHeaderNormalizer.normalize(raw) else { return nil }
        self.apiCookieHeader = normalized
        self.dashboardCookieHeader = normalized
        self.rateLimitCookieHeader = normalized
    }

    init?(cachedHeader raw: String?) {
        var valuesByName: [String: String] = [:]
        for pair in CookieHeaderNormalizer.pairs(from: raw ?? "") {
            valuesByName[pair.name] = pair.value
        }
        if let encodedAPI = valuesByName[Self.cachedAPIHeaderName],
           let encodedDashboard = valuesByName[Self.cachedDashboardHeaderName],
           let encodedRateLimit = valuesByName[Self.cachedRateLimitHeaderName],
           let apiHeader = Self.decodeCachedHeader(encodedAPI),
           let dashboardHeader = Self.decodeCachedHeader(encodedDashboard),
           let normalizedAPI = CookieHeaderNormalizer.normalize(apiHeader),
           let normalizedDashboard = CookieHeaderNormalizer.normalize(dashboardHeader)
        {
            let normalizedRateLimit: String?
            if encodedRateLimit == Self.missingCachedHeaderValue {
                normalizedRateLimit = nil
            } else {
                guard let rateLimitHeader = Self.decodeCachedHeader(encodedRateLimit),
                      let normalized = CookieHeaderNormalizer.normalize(rateLimitHeader)
                else { return nil }
                normalizedRateLimit = normalized
            }
            self.init(
                apiCookieHeader: normalizedAPI,
                dashboardCookieHeader: normalizedDashboard,
                rateLimitCookieHeader: normalizedRateLimit)
            return
        }
        return nil
    }

    init?(alibabaTokenPlanCachedHeader raw: String?) {
        self.init(cachedHeader: raw)
    }

    var cacheCookieHeader: String {
        let encodedRateLimit = self.rateLimitCookieHeader.map(Self.encodeCachedHeader) ??
            Self.missingCachedHeaderValue
        return [
            "\(Self.cachedAPIHeaderName)=\(Self.encodeCachedHeader(self.apiCookieHeader))",
            "\(Self.cachedDashboardHeaderName)=\(Self.encodeCachedHeader(self.dashboardCookieHeader))",
            "\(Self.cachedRateLimitHeaderName)=\(encodedRateLimit)",
        ].joined(separator: "; ")
    }

    func cacheAlibabaTokenPlanCookieHeader() -> String {
        self.cacheCookieHeader
    }

    var apiCookieNames: [String] {
        Self.cookieNames(from: self.apiCookieHeader)
    }

    var dashboardCookieNames: [String] {
        Self.cookieNames(from: self.dashboardCookieHeader)
    }

    var rateLimitCookieNames: [String] {
        Self.cookieNames(from: self.rateLimitCookieHeader ?? "")
    }

    func hasCookie(named name: String) -> Bool {
        Self.cookieNames(from: self.apiCookieHeader).contains(name) ||
            Self.cookieNames(from: self.dashboardCookieHeader).contains(name) ||
            Self.cookieNames(from: self.rateLimitCookieHeader ?? "").contains(name)
    }

    private static func cookieNames(from header: String) -> [String] {
        CookieHeaderNormalizer.pairs(from: header)
            .map(\.name)
            .filter { !$0.isEmpty }
            .uniquedSorted()
    }

    private static func encodeCachedHeader(_ header: String) -> String {
        Data(header.utf8).base64EncodedString()
    }

    private static func decodeCachedHeader(_ encoded: String) -> String? {
        guard let data = Data(base64Encoded: encoded) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

enum AlibabaTokenPlanCookieHeader {
    static func headers(
        from cookies: [HTTPCookie],
        region: AlibabaTokenPlanAPIRegion = .international,
        environment: [String: String] = ProcessInfo.processInfo.environment) -> AlibabaTokenPlanCookieHeaders?
    {
        guard let apiHeader = OneConsoleCookieHeaderBuilder.header(
            from: cookies,
            targetURL: AlibabaTokenPlanUsageFetcher.resolveQuotaURL(region: region, environment: environment)),
            let dashboardHeader = OneConsoleCookieHeaderBuilder.header(
                from: cookies,
                targetURL: AlibabaTokenPlanUsageFetcher.dashboardURL(region: region, environment: environment))
        else {
            return nil
        }
        let rateLimitHeader = OneConsoleCookieHeaderBuilder.header(
            from: cookies,
            targetURL: AlibabaTokenPlanUsageFetcher.resolveRateLimitURL(
                region: region,
                environment: environment))
        return AlibabaTokenPlanCookieHeaders(
            apiCookieHeader: apiHeader,
            dashboardCookieHeader: dashboardHeader,
            rateLimitCookieHeader: rateLimitHeader)
    }
}
