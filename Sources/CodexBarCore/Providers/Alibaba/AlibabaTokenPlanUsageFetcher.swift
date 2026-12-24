// The v0.47 Personal/Solo response family shares one authenticated transport
// and compatibility parser with the fork's regional endpoint fallbacks.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum AlibabaTokenPlanUsageError: LocalizedError, Sendable, Equatable {
    case loginRequired
    case invalidCredentials
    case apiError(String)
    case networkError(String)
    case parseFailed(String)
    /// The Personal gateway returned a 200 "Success" envelope with no rolling-window payload — a
    /// transient server-side quirk, not a real parse failure. Retried before it ever surfaces.
    case usageWindowsUnavailable

    public var errorDescription: String? {
        switch self {
        case .loginRequired:
            "Alibaba Token Plan login required."
        case .invalidCredentials:
            "Alibaba Token Plan credentials are invalid."
        case let .apiError(message):
            "Alibaba Token Plan API error: \(message)"
        case let .networkError(message):
            "Alibaba Token Plan network error: \(message)"
        case let .parseFailed(message):
            "Could not parse Alibaba Token Plan usage: \(message)"
        case .usageWindowsUnavailable:
            "Alibaba Token Plan usage is temporarily unavailable; it will refresh automatically."
        }
    }

    var isCredentialFailure: Bool {
        switch self {
        case .loginRequired, .invalidCredentials:
            true
        case .apiError, .networkError, .parseFailed, .usageWindowsUnavailable:
            false
        }
    }
}

// swiftlint:disable:next type_body_length
public struct AlibabaTokenPlanUsageFetcher: Sendable {
    private struct SubscriptionSummaryContext: Sendable {
        let url: URL
        let cookieHeader: String
        let secToken: String?
        let region: AlibabaTokenPlanAPIRegion
        @ProcessEnvironment private(set) var environment: [String: String]
        let now: Date
    }

    private struct PersonalAPIContext: Sendable {
        let apiCookieHeader: String
        let secToken: String?
        let region: AlibabaTokenPlanAPIRegion
        @ProcessEnvironment private(set) var environment: [String: String]
        let now: Date
        let session: any ProviderHTTPTransport
    }

    private struct RateLimitContext: Sendable {
        let cookieHeader: String
        let secToken: String
        let region: AlibabaTokenPlanAPIRegion
        @ProcessEnvironment private(set) var environment: [String: String]
        let now: Date
    }

    static let usageSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    private static let log = CodexBarLog.logger("alibaba-token-plan")
    private static let bssServiceCode = "BssOpenAPI-V3"
    private static let subscriptionSummaryAction = "GetSubscriptionSummary"
    private static let rateLimitMergeGrace: Duration = .seconds(2)
    private static let rateLimitFallbackGrace: Duration = .seconds(5)
    private static let personalConsoleProduct = "sfm_bailian"
    private static let personalUsageAPI = "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/usage"
    private static let personalSubscriptionAPI = "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/subscription"
    private static let personalQuotaConfigAPI = "zeldaHttp.apikeyMgr./tokenplan/personal/api/v2/quota-config"
    /// The Personal usage gateway intermittently answers with a 200 "Success" envelope that omits the
    /// rolling-window payload; an immediate re-request usually returns it. Bounded so a genuinely empty
    /// stretch still degrades quickly.
    private static let personalUsageMaxAttempts = 3
    private static let personalUsageRetryDelayNanoseconds: UInt64 = 400_000_000
    private static let browserLikeUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"
    private static let safariLikeUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
        "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.3 Safari/605.1.15"

    public static var dashboardURL: URL {
        Self.dashboardURL(region: .international, environment: ProcessInfo.processInfo.environment)
    }

    public static func dashboardURL(
        region: AlibabaTokenPlanAPIRegion,
        environment: [String: String] = ProcessInfo.processInfo.environment) -> URL
    {
        AlibabaConsoleURL.replacingHost(
            of: region.dashboardURL, with: AlibabaTokenPlanSettingsReader.hostOverride(environment: environment))
    }

    static func personalDashboardURL(
        region: AlibabaTokenPlanAPIRegion,
        environment: [String: String]) -> URL
    {
        guard let override = self.rateLimitOverrideBaseURL(environment: environment),
              var components = URLComponents(url: override, resolvingAgainstBaseURL: false),
              let personalComponents = URLComponents(
                  url: region.personalDashboardURL,
                  resolvingAgainstBaseURL: false)
        else {
            return region.personalDashboardURL
        }
        components.path = personalComponents.path
        components.percentEncodedQuery = personalComponents.percentEncodedQuery
        components.fragment = personalComponents.fragment
        return components.url ?? region.personalDashboardURL
    }

    public static func fetchUsage(
        cookieHeader: String,
        region: AlibabaTokenPlanAPIRegion = .international,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date()) async throws -> AlibabaTokenPlanUsageSnapshot
    {
        guard let headers = AlibabaTokenPlanCookieHeaders(singleHeader: cookieHeader) else {
            throw AlibabaTokenPlanSettingsError.invalidCookie
        }
        return try await self.fetchUsage(
            apiCookieHeader: headers.apiCookieHeader,
            dashboardCookieHeader: headers.dashboardCookieHeader,
            rateLimitCookieHeader: headers.rateLimitCookieHeader,
            region: region,
            environment: environment,
            now: now)
    }

    static func fetchUsage(
        apiCookieHeader: String,
        dashboardCookieHeader: String,
        rateLimitCookieHeader: String?,
        region: AlibabaTokenPlanAPIRegion = .international,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date(),
        propagateCredentialFailures: Bool = false,
        session overrideSession: URLSession? = nil) async throws -> AlibabaTokenPlanUsageSnapshot
    {
        guard let normalizedAPIHeader = CookieHeaderNormalizer.normalize(apiCookieHeader),
              let normalizedDashboardHeader = CookieHeaderNormalizer.normalize(dashboardCookieHeader)
        else {
            throw AlibabaTokenPlanSettingsError.invalidCookie
        }
        let normalizedRateLimitHeader = CookieHeaderNormalizer.normalize(rateLimitCookieHeader)

        let url = self.resolveQuotaURL(region: region, environment: environment)
        let apiRedirectDiagnostics = RedirectDiagnostics(cookieHeader: normalizedAPIHeader)
        let rateLimitRedirectDiagnostics = RedirectDiagnostics(cookieHeader: normalizedRateLimitHeader ?? "")
        let dashboardRedirectDiagnostics = RedirectDiagnostics(cookieHeader: normalizedDashboardHeader)
        let session = overrideSession ?? Self.usageSession
        let apiSession = ProviderHTTPTransportHandler { request in
            try await session.proxyData(for: request, delegate: apiRedirectDiagnostics)
        }
        let rateLimitSession = ProviderHTTPTransportHandler { request in
            try await session.proxyData(for: request, delegate: rateLimitRedirectDiagnostics)
        }
        let dashboardSession = ProviderHTTPTransportHandler { request in
            try await session.proxyData(for: request, delegate: dashboardRedirectDiagnostics)
        }

        let secToken = await self.resolveSECToken(
            dashboardCookieHeader: normalizedDashboardHeader,
            apiCookieHeader: normalizedAPIHeader,
            region: region,
            environment: environment,
            session: dashboardSession)
        if region.usesPersonalTokenPlanAPI {
            // Some Personal accounts require a dashboard token for workspace access. Others allow cookies alone.
            let context = PersonalAPIContext(
                apiCookieHeader: normalizedAPIHeader,
                secToken: secToken,
                region: region,
                environment: environment,
                now: now,
                session: apiSession)
            return try await self.fetchPersonalUsage(context: context)
        }
        let rateLimitTask: Task<AlibabaTokenPlanUsageSnapshot, Error>? = if let secToken,
                                                                            let normalizedRateLimitHeader
        {
            Task {
                try await self.fetchRateLimitUsage(
                    context: RateLimitContext(
                        cookieHeader: normalizedRateLimitHeader,
                        secToken: secToken,
                        region: region,
                        environment: environment,
                        now: now),
                    session: rateLimitSession)
            }
        } else {
            nil
        }
        defer {
            rateLimitTask?.cancel()
        }
        Self.log.info(
            "Fetching Alibaba Token Plan usage",
            metadata: [
                "apiHost": url.host ?? "unknown",
                "region": region.rawValue,
                "apiCookieNames": self.cookieNamesDescription(from: normalizedAPIHeader),
                "rateLimitCookieNames": self.cookieNamesDescription(from: normalizedRateLimitHeader ?? ""),
                "dashboardCookieNames": self.cookieNamesDescription(from: normalizedDashboardHeader),
                "hasCSRF": self.csrfToken(in: normalizedAPIHeader) != nil ? "1" : "0",
                "secTokenSource": secToken == nil ? "missing" : "resolved",
            ])

        let subscriptionSnapshot: AlibabaTokenPlanUsageSnapshot
        do {
            subscriptionSnapshot = try await self.fetchSubscriptionSummary(
                context: SubscriptionSummaryContext(
                    url: url,
                    cookieHeader: normalizedAPIHeader,
                    secToken: secToken,
                    region: region,
                    environment: environment,
                    now: now),
                session: apiSession)
        } catch {
            if propagateCredentialFailures,
               let usageError = error as? AlibabaTokenPlanUsageError,
               usageError.isCredentialFailure
            {
                throw error
            }
            guard let rateLimitTask else { throw error }
            switch await BoundedTaskJoin(sourceTask: rateLimitTask)
                .value(joinGrace: self.rateLimitFallbackGrace)
            {
            case let .value(rateLimitSnapshot):
                Self.log.info(
                    "Alibaba Token Plan subscription summary failed; using rate-limit usage",
                    metadata: ["error": error.localizedDescription])
                return rateLimitSnapshot
            case let .failure(rateLimitError):
                Self.log.info(
                    "Alibaba Token Plan rate-limit request also failed",
                    metadata: ["error": rateLimitError.localizedDescription])
            case .timedOut:
                Self.log.info("Alibaba Token Plan rate-limit fallback timed out")
            }
            throw error
        }
        return try await self.mergeRateLimitTask(
            rateLimitTask,
            into: subscriptionSnapshot,
            joinGrace: self.rateLimitMergeGrace,
            propagateCredentialFailures: propagateCredentialFailures)
    }

    static func mergeRateLimitTask(
        _ rateLimitTask: Task<AlibabaTokenPlanUsageSnapshot, Error>?,
        into subscriptionSnapshot: AlibabaTokenPlanUsageSnapshot,
        joinGrace: Duration,
        propagateCredentialFailures: Bool = false) async throws -> AlibabaTokenPlanUsageSnapshot
    {
        guard let rateLimitTask else { return subscriptionSnapshot }
        switch await BoundedTaskJoin(sourceTask: rateLimitTask).value(joinGrace: joinGrace) {
        case let .value(rateLimitSnapshot):
            return rateLimitSnapshot.mergingSubscriptionSummary(subscriptionSnapshot)
        case let .failure(error):
            if propagateCredentialFailures,
               let usageError = error as? AlibabaTokenPlanUsageError,
               usageError.isCredentialFailure
            {
                throw error
            }
            Self.log.info(
                "Alibaba Token Plan rate-limit request failed; using subscription summary",
                metadata: ["error": error.localizedDescription])
        case .timedOut:
            Self.log.info("Alibaba Token Plan rate-limit request timed out; using subscription summary")
        }
        return subscriptionSnapshot
    }

    private static func fetchSubscriptionSummary(
        context: SubscriptionSummaryContext,
        session: any ProviderHTTPTransport) async throws -> AlibabaTokenPlanUsageSnapshot
    {
        var request = self.quotaRequest(
            url: context.url,
            cookie: context.cookieHeader,
            region: context.region,
            environment: context.environment,
            accept: "*/*")
        request.httpBody = self.subscriptionSummaryRequestBody(region: context.region, secToken: context.secToken)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            Self.log.error(
                "Alibaba Token Plan request failed",
                metadata: [
                    "apiHost": context.url.host ?? "unknown",
                    "error": error.localizedDescription,
                ])
            throw AlibabaTokenPlanUsageError.networkError(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            Self.log.error("Alibaba Token Plan response was not HTTP")
            throw AlibabaTokenPlanUsageError.networkError("Invalid response")
        }
        Self.log.info(
            "Alibaba Token Plan HTTP response",
            metadata: [
                "status": "\(httpResponse.statusCode)",
                "bodyBytes": "\(data.count)",
                "contentType": httpResponse.value(forHTTPHeaderField: "Content-Type") ?? "none",
            ])
        guard httpResponse.statusCode == 200 else {
            if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 || httpResponse.isAlibabaLoginRedirect {
                throw AlibabaTokenPlanUsageError.loginRequired
            }
            Self.log.error("Alibaba Token Plan returned HTTP \(httpResponse.statusCode)")
            throw AlibabaTokenPlanUsageError.apiError("HTTP \(httpResponse.statusCode)")
        }

        return try self.parseUsageSnapshot(from: data, now: context.now)
    }

    private static func fetchRateLimitUsage(
        context: RateLimitContext,
        session: any ProviderHTTPTransport) async throws -> AlibabaTokenPlanUsageSnapshot
    {
        let url = self.resolveRateLimitURL(
            region: context.region,
            environment: context.environment)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.httpBody = self.rateLimitRequestBody(
            cookieHeader: context.cookieHeader,
            secToken: context.secToken,
            region: context.region,
            environment: context.environment)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(context.cookieHeader, forHTTPHeaderField: "Cookie")
        if let csrf = self.extractCookieValue(name: "login_aliyunid_csrf", from: context.cookieHeader) ??
            self.extractCookieValue(name: "csrf", from: context.cookieHeader)
        {
            request.setValue(csrf, forHTTPHeaderField: "x-xsrf-token")
            request.setValue(csrf, forHTTPHeaderField: "x-csrf-token")
        }
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(Self.browserLikeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(
            self.rateLimitOriginURLString(
                region: context.region,
                environment: context.environment),
            forHTTPHeaderField: "Origin")
        request.setValue(
            self.personalDashboardURL(
                region: context.region,
                environment: context.environment).absoluteString,
            forHTTPHeaderField: "Referer")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AlibabaTokenPlanUsageError.networkError(error.localizedDescription)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AlibabaTokenPlanUsageError.networkError("Invalid rate-limit response")
        }
        guard httpResponse.statusCode == 200 else {
            if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                throw AlibabaTokenPlanUsageError.loginRequired
            }
            throw AlibabaTokenPlanUsageError.apiError("HTTP \(httpResponse.statusCode)")
        }
        return try self.parseRateLimitUsageSnapshot(from: data, now: context.now)
    }

    private static func rateLimitRequestBody(
        cookieHeader: String,
        secToken: String,
        region: AlibabaTokenPlanAPIRegion,
        environment: [String: String]) -> Data
    {
        let traceID = UUID().uuidString.lowercased()
        var cornerstoneParam: [String: Any] = [
            "feTraceId": traceID,
            "feURL": self.personalDashboardURL(region: region, environment: environment).absoluteString,
            "protocol": "V2",
            "console": "ONE_CONSOLE",
            "productCode": "p_efm",
            "switchAgent": 1_233_135,
            "switchUserType": 3,
            "domain": region.consoleDomain,
            "consoleSite": region.consoleSite,
            "userNickName": "",
            "userPrincipalName": "",
            "xsp_lang": "en-US",
        ]
        if let anonymousID = self.extractCookieValue(name: "cna", from: cookieHeader),
           !anonymousID.isEmpty
        {
            cornerstoneParam["X-Anonymous-Id"] = anonymousID
        }
        let paramsObject: [String: Any] = [
            "Api": region.rateLimitAPIName,
            "V": "1.0",
            "Data": [
                "cornerstoneParam": cornerstoneParam,
            ],
        ]
        guard let paramsData = try? JSONSerialization.data(withJSONObject: paramsObject, options: []),
              let paramsString = String(data: paramsData, encoding: .utf8)
        else {
            return Data()
        }
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "params", value: paramsString),
            URLQueryItem(name: "region", value: region.currentRegionID),
            URLQueryItem(name: "sec_token", value: secToken),
        ]
        return Data((components.percentEncodedQuery ?? "").utf8)
    }

    static func resolveRateLimitURL(
        region: AlibabaTokenPlanAPIRegion,
        environment: [String: String]) -> URL
    {
        guard let override = self.rateLimitOverrideBaseURL(environment: environment),
              var components = URLComponents(url: override, resolvingAgainstBaseURL: false),
              let rateLimitComponents = URLComponents(
                  url: region.rateLimitURL,
                  resolvingAgainstBaseURL: false)
        else {
            return region.rateLimitURL
        }
        components.path = rateLimitComponents.path
        components.percentEncodedQuery = rateLimitComponents.percentEncodedQuery
        components.fragment = rateLimitComponents.fragment
        return components.url ?? region.rateLimitURL
    }

    static func rateLimitOriginURLString(
        region: AlibabaTokenPlanAPIRegion,
        environment: [String: String]) -> String
    {
        guard self.rateLimitOverrideBaseURL(environment: environment) != nil else {
            return region.dashboardOriginURLString
        }
        return self.originURLString(for: self.resolveRateLimitURL(
            region: region,
            environment: environment)) ?? region.dashboardOriginURLString
    }

    private static func rateLimitOverrideBaseURL(environment: [String: String]) -> URL? {
        if let quotaURL = AlibabaTokenPlanSettingsReader.quotaURL(environment: environment) {
            return quotaURL
        }
        guard let host = AlibabaTokenPlanSettingsReader.hostOverride(environment: environment) else {
            return nil
        }
        return ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: host)
    }

    private static func originURLString(for url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = url.port
        return components.string
    }

    static func resolveQuotaURL(
        region: AlibabaTokenPlanAPIRegion,
        environment: [String: String]) -> URL
    {
        if let override = AlibabaTokenPlanSettingsReader.quotaURL(environment: environment) {
            return override
        }
        return AlibabaConsoleURL.replacingHost(
            of: self.defaultQuotaURL(region: region), with: AlibabaTokenPlanSettingsReader.hostOverride(
                environment: environment))
    }

    static func defaultQuotaURL(region: AlibabaTokenPlanAPIRegion) -> URL {
        var components = URLComponents(string: region.quotaBaseURLString)!
        components.path = "/data/api.json"
        components.queryItems = if region.usesPersonalTokenPlanAPI {
            [
                URLQueryItem(name: "action", value: region.personalAPIAction),
                URLQueryItem(name: "product", value: Self.personalConsoleProduct),
                URLQueryItem(name: "api", value: Self.personalUsageAPI),
                URLQueryItem(name: "_v", value: "undefined"),
            ]
        } else {
            [
                URLQueryItem(name: "action", value: Self.subscriptionSummaryAction),
                URLQueryItem(name: "product", value: Self.bssServiceCode),
                URLQueryItem(name: "_tag", value: ""),
            ]
        }
        return components.url!
    }

    static func validatedPayload(from data: Data) throws -> [String: Any] {
        guard !data.isEmpty else {
            throw AlibabaTokenPlanUsageError.parseFailed("Empty response body")
        }

        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            if self.isLikelyLoginHTML(data) {
                throw AlibabaTokenPlanUsageError.loginRequired
            }
            throw AlibabaTokenPlanUsageError.parseFailed("Invalid JSON response")
        }
        let expanded = OneConsoleJSON.expandEmbeddedJSON(object)
        guard let dictionary = expanded as? [String: Any] else {
            throw AlibabaTokenPlanUsageError.parseFailed("Unexpected payload")
        }

        try self.throwIfErrorPayload(dictionary)
        return dictionary
    }

    static func parseUsageSnapshot(from data: Data, now: Date = Date()) throws -> AlibabaTokenPlanUsageSnapshot {
        let dictionary = try self.validatedPayload(from: data)

        let summary = self.findSubscriptionSummary(in: dictionary) ?? dictionary
        let total = self.anyDouble(for: Self.totalQuotaKeys, in: summary)
        let remaining = self.anyDouble(for: Self.remainingQuotaKeys, in: summary)
        let used = self.anyDouble(for: Self.usedQuotaKeys, in: summary) ??
            total.flatMap { total in remaining.map { max(0, total - $0) } }
        let resetsAt = self.findResetDate(in: summary) ?? self.findResetDate(in: dictionary)
        let totalCount = self.anyDouble(for: Self.subscriptionCountKeys, in: summary)
        let planName = self
            .findFirstString(forKeys: self.planNameKeys, in: summary) ??
            ((totalCount ?? 0) > 0 || total != nil ? "TOKEN PLAN" : nil)

        if planName == nil, total == nil, used == nil, remaining == nil, totalCount == nil {
            let diagnostics = self.payloadDiagnostics(payload: dictionary)
            Self.log.error("Alibaba Token Plan payload missing expected fields: \(diagnostics)")
            throw AlibabaTokenPlanUsageError.parseFailed("Missing token plan data (\(diagnostics))")
        }

        return AlibabaTokenPlanUsageSnapshot(
            planName: planName,
            usedQuota: used,
            totalQuota: total,
            remainingQuota: remaining,
            resetsAt: resetsAt,
            updatedAt: now)
    }

    static func parseRateLimitUsageSnapshot(
        from data: Data,
        now: Date = Date()) throws -> AlibabaTokenPlanUsageSnapshot
    {
        guard !data.isEmpty else {
            throw AlibabaTokenPlanUsageError.parseFailed("Empty response body")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            if self.isLikelyLoginHTML(data) {
                throw AlibabaTokenPlanUsageError.loginRequired
            }
            throw AlibabaTokenPlanUsageError.parseFailed("Invalid JSON response")
        }
        let expanded = OneConsoleJSON.expandEmbeddedJSON(object)
        guard let dictionary = expanded as? [String: Any] else {
            throw AlibabaTokenPlanUsageError.parseFailed("Unexpected payload")
        }
        try self.throwIfErrorPayload(dictionary)

        let rateKeys = [
            "per5HourPercentage",
            "per1WeekPercentage",
            "per5HourResetTime",
            "per1WeekResetTime",
        ]
        guard let usage = OneConsoleJSON.findObject(containingAnyOf: Set(rateKeys), in: dictionary) else {
            throw AlibabaTokenPlanUsageError.parseFailed("Missing rate-limit usage")
        }
        let fiveHour = self.normalizedUsedPercent(self.parseDouble(usage["per5HourPercentage"]))
        let sevenDay = self.normalizedUsedPercent(self.parseDouble(usage["per1WeekPercentage"]))
        guard fiveHour != nil || sevenDay != nil else {
            throw AlibabaTokenPlanUsageError.parseFailed("Missing rate-limit usage")
        }

        return AlibabaTokenPlanUsageSnapshot(
            planName: "TOKEN PLAN",
            usedQuota: nil,
            totalQuota: nil,
            remainingQuota: nil,
            resetsAt: nil,
            fiveHourUsedPercent: fiveHour,
            fiveHourResetsAt: self.parseDate(usage["per5HourResetTime"]),
            sevenDayUsedPercent: sevenDay,
            sevenDayResetsAt: self.parseDate(usage["per1WeekResetTime"]),
            updatedAt: now)
    }

    private static func normalizedUsedPercent(_ raw: Double?) -> Double? {
        guard let raw, raw >= 0 else { return nil }
        if raw <= 1 {
            return raw * 100
        }
        guard raw <= 100 else { return nil }
        return raw
    }

    private static func fetchPersonalUsage(context: PersonalAPIContext) async throws -> AlibabaTokenPlanUsageSnapshot {
        self.log.info(
            "Fetching Alibaba Token Plan Personal usage",
            metadata: [
                "apiHost": self.resolveQuotaURL(
                    region: context.region,
                    environment: context.environment).host ?? "unknown",
                "region": context.region.rawValue,
                "apiCookieNames": self.cookieNamesDescription(from: context.apiCookieHeader),
                "hasCSRF": self.csrfToken(in: context.apiCookieHeader) != nil ? "1" : "0",
                "secTokenSource": context.secToken == nil ? "missing" : "resolved",
            ])

        let subscriptionData = await self.fetchOptionalPersonalAPI(
            api: self.personalSubscriptionAPI,
            dataParameters: ["commodityCode": context.region.tokenPlanProductCode],
            context: context)
        let quotaConfigData = await self.fetchOptionalPersonalAPI(
            api: self.personalQuotaConfigAPI,
            dataParameters: [:],
            context: context)

        // The Personal usage gateway intermittently returns a 200 "Success" with an empty payload
        // (no rolling-window fields). It is usually populated on an immediate re-request, so retry a
        // few times before surfacing the transient gap — which keeps the last-good card and shows a
        // "temporarily unavailable" note rather than a hard "could not parse" error.
        for attempt in 0..<Self.personalUsageMaxAttempts {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: Self.personalUsageRetryDelayNanoseconds)
            }
            do {
                let usageData = try await self.fetchPersonalAPI(
                    api: self.personalUsageAPI,
                    dataParameters: [:],
                    context: context)
                return try AlibabaTokenPlanPersonalUsageParser.parse(
                    from: usageData,
                    subscriptionData: subscriptionData,
                    quotaConfigData: quotaConfigData,
                    now: context.now)
            } catch AlibabaTokenPlanUsageError.usageWindowsUnavailable {
                Self.log.info(
                    "Alibaba Token Plan Personal usage returned no windows; retrying",
                    metadata: ["attempt": "\(attempt + 1)", "max": "\(Self.personalUsageMaxAttempts)"])
                continue
            }
        }
        throw AlibabaTokenPlanUsageError.usageWindowsUnavailable
    }

    private static func fetchOptionalPersonalAPI(
        api: String,
        dataParameters: [String: String],
        context: PersonalAPIContext) async -> Data?
    {
        do {
            return try await self.fetchPersonalAPI(
                api: api,
                dataParameters: dataParameters,
                context: context)
        } catch {
            self.log.warning(
                "Optional Alibaba Token Plan Personal metadata fetch failed",
                metadata: ["api": api, "error": error.localizedDescription])
            return nil
        }
    }

    private static func fetchPersonalAPI(
        api: String,
        dataParameters: [String: String],
        context: PersonalAPIContext) async throws -> Data
    {
        let url = self.personalAPIURL(api: api, region: context.region, environment: context.environment)
        var request = self.quotaRequest(
            url: url,
            cookie: context.apiCookieHeader,
            region: context.region,
            environment: context.environment,
            accept: "application/json, text/plain, */*")
        request.httpBody = try self.personalAPIRequestBody(api: api, dataParameters: dataParameters, context: context)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await context.session.data(for: request)
        } catch {
            throw AlibabaTokenPlanUsageError.networkError(error.localizedDescription)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AlibabaTokenPlanUsageError.networkError("Invalid response")
        }
        Self.log.info(
            "Alibaba Token Plan Personal HTTP response",
            metadata: [
                "api": api,
                "status": "\(httpResponse.statusCode)",
                "bodyBytes": "\(data.count)",
                "contentType": httpResponse.value(forHTTPHeaderField: "Content-Type") ?? "none",
            ])
        guard httpResponse.statusCode == 200 else {
            if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 || httpResponse.isAlibabaLoginRedirect {
                throw AlibabaTokenPlanUsageError.loginRequired
            }
            throw AlibabaTokenPlanUsageError.apiError("HTTP \(httpResponse.statusCode)")
        }
        return data
    }

    private static func quotaRequest(
        url: URL,
        cookie: String,
        region: AlibabaTokenPlanAPIRegion,
        environment: [String: String],
        accept: String) -> URLRequest
    {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue(Self.browserLikeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(region.dashboardOriginURLString, forHTTPHeaderField: "Origin")
        request.setValue(
            self.dashboardURL(region: region, environment: environment).absoluteString, forHTTPHeaderField: "Referer")
        if let csrf = self.csrfToken(in: cookie) {
            request.setValue(csrf, forHTTPHeaderField: "x-xsrf-token")
            request.setValue(csrf, forHTTPHeaderField: "x-csrf-token")
        }
        return request
    }

    private static func personalAPIURL(
        api: String,
        region: AlibabaTokenPlanAPIRegion,
        environment: [String: String]) -> URL
    {
        let usageURL = self.resolveQuotaURL(region: region, environment: environment)
        var components = URLComponents(url: usageURL, resolvingAgainstBaseURL: false)!
        var queryItems = components.queryItems ?? []
        queryItems.removeAll { $0.name == "api" }
        queryItems.append(URLQueryItem(name: "api", value: api))
        components.queryItems = queryItems
        return components.url ?? usageURL
    }

    private static func personalAPIRequestBody(
        api: String,
        dataParameters: [String: String],
        context: PersonalAPIContext) throws -> Data
    {
        let dashboardURL = self.dashboardURL(region: context.region, environment: context.environment)
        // NOTE: `cornerstoneParam` must not carry a hardcoded `switchAgent`.
        // The gateway binds that value to a specific account's workspace, so a
        // captured agent ID makes every other account fail with
        // `BailianGateway.Workspace.NotAuthorised`. Omitting it lets the gateway
        // resolve the session's default workspace.
        var cornerstone: [String: Any] = [
            "feTraceId": UUID().uuidString.lowercased(),
            "feURL": dashboardURL.absoluteString,
            "protocol": "V2",
            "console": "ONE_CONSOLE",
            "productCode": "p_efm",
            "switchUserType": 3,
            "domain": dashboardURL.host ?? "",
            "consoleSite": context.region.personalConsoleSite,
            "userNickName": "",
            "userPrincipalName": "",
            "xsp_lang": "en-US",
        ]
        if let anonymousID = self.extractCookieValue(name: "cna", from: context.apiCookieHeader),
           !anonymousID.isEmpty
        {
            cornerstone["X-Anonymous-Id"] = anonymousID
        }
        var apiData = dataParameters as [String: Any]
        apiData["cornerstoneParam"] = cornerstone
        let params: [String: Any] = [
            "Api": api,
            "V": "1.0",
            "Data": apiData,
        ]
        let paramsData = try JSONSerialization.data(withJSONObject: params)
        guard let paramsJSON = String(data: paramsData, encoding: .utf8) else {
            throw AlibabaTokenPlanUsageError.parseFailed("Could not encode request parameters")
        }

        var fields = [
            ("product", self.personalConsoleProduct),
            ("action", context.region.personalAPIAction),
            ("region", context.region.currentRegionID),
            ("language", "en-US"),
            ("params", paramsJSON),
        ]
        if let secToken = context.secToken, !secToken.isEmpty {
            fields.append(("sec_token", secToken))
        }
        return FormURLEncoding.body(fields)
    }

    private static func subscriptionSummaryRequestBody(region: AlibabaTokenPlanAPIRegion, secToken: String?) -> Data {
        let paramsObject = ["ProductCode": region.tokenPlanProductCode]
        guard let paramsData = try? JSONSerialization.data(withJSONObject: paramsObject, options: []),
              let paramsString = String(data: paramsData, encoding: .utf8)
        else {
            return Data()
        }

        var fields = [
            ("product", Self.bssServiceCode),
            ("action", Self.subscriptionSummaryAction),
            ("params", paramsString),
            ("region", region.currentRegionID),
        ]
        if let secToken, !secToken.isEmpty {
            fields.append(("sec_token", secToken))
        }
        return FormURLEncoding.body(fields)
    }

    private static func resolveSECToken(
        dashboardCookieHeader: String,
        apiCookieHeader: String,
        region: AlibabaTokenPlanAPIRegion,
        environment: [String: String],
        session: any ProviderHTTPTransport) async -> String?
    {
        let cookieSECToken = self.extractCookieValue(name: "sec_token", from: dashboardCookieHeader) ??
            self.extractCookieValue(name: "sec_token", from: apiCookieHeader)
        var request = URLRequest(url: self.dashboardURL(region: region, environment: environment))
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue(dashboardCookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(Self.safariLikeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(
            "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            forHTTPHeaderField: "Accept")
        // The OneConsole shell only server-renders `window.ALIYUN_CONSOLE_CONFIG.SEC_TOKEN` for a
        // genuine same-origin document navigation; a bare request receives a token-less shell, so the
        // Personal `sec_token` can never be scraped. Send the browser-navigation headers so the shell
        // includes it (mainland Personal/Solo rejects the API without it — fixes #2500/#2349/#2370).
        if let origin = request.url.flatMap(\.host).map({ "https://\($0)/" }) {
            request.setValue(origin, forHTTPHeaderField: "Referer")
        }
        request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
        request.setValue("navigate", forHTTPHeaderField: "Sec-Fetch-Mode")
        request.setValue("document", forHTTPHeaderField: "Sec-Fetch-Dest")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        if let (data, response) = try? await session.data(for: request),
           let httpResponse = response as? HTTPURLResponse,
           httpResponse.statusCode == 200,
           let html = String(data: data, encoding: .utf8),
           let token = self.extractSECToken(from: html)
        {
            Self.log.info(
                "Resolved Alibaba Token Plan sec_token from dashboard HTML",
                metadata: [
                    "dashboardHost": request.url?.host ?? "unknown",
                    "htmlBytes": "\(data.count)",
                ])
            return token
        }

        if let token = await self.fetchSECTokenFromUserInfo(
            cookieHeader: dashboardCookieHeader,
            region: region,
            environment: environment,
            session: session)
        {
            return token
        }

        if let cookieSECToken, !cookieSECToken.isEmpty {
            Self.log.info("Resolved Alibaba Token Plan sec_token from cookies")
            return cookieSECToken
        }

        Self.log.info(
            "Alibaba Token Plan sec_token missing; continuing with cookie-only request",
            metadata: [
                "dashboardCookieNames": self.cookieNamesDescription(from: dashboardCookieHeader),
                "apiCookieNames": self.cookieNamesDescription(from: apiCookieHeader),
            ])
        return nil
    }

    private static func fetchSECTokenFromUserInfo(
        cookieHeader: String,
        region: AlibabaTokenPlanAPIRegion,
        environment: [String: String],
        session: any ProviderHTTPTransport) async -> String?
    {
        let baseURL = self.consoleBaseURL(region: region, environment: environment)
        let userInfoURL = baseURL.appendingPathComponent("tool/user/info.json")
        var request = URLRequest(url: userInfoURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue(Self.safariLikeUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let referer = baseURL.absoluteString.hasSuffix("/") ? baseURL.absoluteString : "\(baseURL.absoluteString)/"
        request.setValue(referer, forHTTPHeaderField: "Referer")

        guard let (data, response) = try? await session.data(for: request),
              let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data, options: [])
        else {
            return nil
        }

        let expanded = OneConsoleJSON.expandEmbeddedJSON(object)
        guard let token = self.findFirstString(forKeys: ["secToken", "sec_token"], in: expanded),
              !token.isEmpty
        else {
            return nil
        }

        Self.log.info(
            "Resolved Alibaba Token Plan sec_token from user info",
            metadata: [
                "userInfoHost": userInfoURL.host ?? "unknown",
                "bodyBytes": "\(data.count)",
            ])
        return token
    }

    private static func consoleBaseURL(
        region: AlibabaTokenPlanAPIRegion,
        environment: [String: String]) -> URL
    {
        let dashboard = self.dashboardURL(region: region, environment: environment)
        var components = URLComponents()
        components.scheme = dashboard.scheme
        components.host = dashboard.host
        components.port = dashboard.port
        return components.url ?? URL(string: region.dashboardOriginURLString)!
    }

    private final class RedirectDiagnostics: NSObject, URLSessionTaskDelegate {
        private let cookieHeader: String

        init(cookieHeader: String) {
            self.cookieHeader = cookieHeader
        }

        func urlSession(
            _: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void)
        {
            guard let original = task.originalRequest else { return completionHandler(nil) }
            AlibabaTokenPlanUsageFetcher.log.info("Alibaba Token Plan redirect", metadata: [
                "status": "\(response.statusCode)",
                "from": response.url?.host ?? "unknown",
                "to": request.url?.host ?? "unknown",
            ])
            completionHandler(AlibabaTokenPlanUsageFetcher.redirectedRequest(
                original: original, response: response, request: request, cookieHeader: self.cookieHeader))
        }
    }

    static func redirectedRequest(
        original: URLRequest,
        response: HTTPURLResponse,
        request: URLRequest,
        cookieHeader: String) -> URLRequest?
    {
        guard let origin = original.url, !response.isAlibabaLoginRedirect,
              ProviderNetworkProxy.allowsRedirect(from: response.url, to: request.url)
        else { return nil }
        // Each task carries just one header. Pin it to the original origin across the entire redirect chain.
        let routing = OneConsoleCookieRouting(
            apiURL: origin, dashboardURL: origin, apiCookieHeader: cookieHeader, dashboardCookieHeader: cookieHeader)
        return routing.redirectedRequest(forRedirectFrom: original, response: response, to: request)
    }

    static func throwIfErrorPayload(_ dictionary: [String: Any]) throws {
        if self.parseBool(dictionary["successResponse"]) == false {
            if let statusCode = self.findFirstInt(forKeys: ["statusCode", "status_code", "code"], in: dictionary),
               statusCode == 401 || statusCode == 403
            {
                throw AlibabaTokenPlanUsageError.invalidCredentials
            }
            let code = self.findFirstString(forKeys: ["errorCode", "code", "status", "statusCode"], in: dictionary)
            let message = self.findFirstString(
                forKeys: ["errorMsg", "message", "msg", "statusMessage"],
                in: dictionary) ??
                code ??
                "request was not successful"
            try self.checkAuthentication(code: code, message: message)
            throw AlibabaTokenPlanUsageError.apiError(message)
        }

        // An outer 200 can mask a gateway error. Read the details from the first failing frame.
        if let frame = OneConsoleJSON.firstMatch(in: dictionary, transform: { dict in
            self.parseBool(dict["success"]) == false || self.parseBool(dict["Success"]) == false ? dict : nil
        }) {
            let code = self.findFirstString(forKeys: ["errorCode", "Code", "code"], in: frame) ??
                self.findFirstString(forKeys: ["errorCode", "Code", "code"], in: dictionary)
            let message = self.findFirstString(forKeys: ["errorMsg", "Message", "message", "msg"], in: frame) ??
                self.findFirstString(
                    forKeys: ["errorMsg", "Message", "message", "msg", "Code", "code"],
                    in: dictionary) ?? "request was not successful"
            try self.checkAuthentication(code: code, message: message)
            throw AlibabaTokenPlanUsageError.apiError(message)
        }

        if let statusCode = self.findFirstInt(forKeys: ["statusCode", "status_code", "code"], in: dictionary),
           statusCode != 0,
           statusCode != 200
        {
            let message = self.findFirstString(
                forKeys: ["statusMessage", "status_msg", "message", "msg"],
                in: dictionary)
                ?? "status code \(statusCode)"
            if statusCode == 401 || statusCode == 403 {
                throw AlibabaTokenPlanUsageError.invalidCredentials
            }
            throw AlibabaTokenPlanUsageError.apiError(message)
        }

        try self.checkAuthentication(
            code: self.findFirstString(forKeys: ["errorCode", "code", "status", "statusCode"], in: dictionary),
            message: self.findFirstString(forKeys: ["errorMsg", "message", "msg", "statusMessage"], in: dictionary))
    }

    private static func checkAuthentication(code: String?, message: String?) throws {
        let combined = [code, message]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        if ["login", "tokenerror", "request has expired", "refresh page", "请求已经过期"].contains(where: combined.contains) {
            throw AlibabaTokenPlanUsageError.loginRequired
        }
        // Workspace permission failures are not credential failures. Treating
        // them as such would evict a valid browser session and repeat the same
        // failure after re-importing it.
        if combined.contains("workspace.notauthorised") ||
            combined.contains("workspace.notauthorized")
        {
            return
        }
        let denied = [
            "notauthorised", "notauthorized", "not authorised", "not authorized",
            "unauthorised", "unauthorized", "access denied", "forbidden",
        ]
        if denied.contains(where: combined.contains) {
            throw AlibabaTokenPlanUsageError.invalidCredentials
        }
    }

    private static let planNameKeys = [
        "planName",
        "plan_name",
        "packageName",
        "package_name",
        "commodityName",
        "commodity_name",
        "specType",
        "SpecType",
        "instanceName",
        "instance_name",
        "displayName",
        "display_name",
        "ProductName",
        "productName",
        "name",
        "title",
        "planType",
        "plan_type",
    ]
    private static let usedQuotaKeys = [
        "usedQuota",
        "used_quota",
        "usedCredits",
        "usedCredit",
        "consumedCredits",
        "usage",
        "used",
        "usedAmount",
        "consumeAmount",
        "usedValue",
        "UsedValue",
        "consumedValue",
        "ConsumedValue",
    ]
    private static let totalQuotaKeys = [
        "totalQuota",
        "total_quota",
        "totalCredits",
        "totalCredit",
        "quota",
        "creditLimit",
        "creditsTotal",
        "monthlyTotalQuota",
        "amount",
        "totalValue",
        "TotalValue",
        "cycleTotalValue",
        "CycleTotalValue",
    ]
    private static let remainingQuotaKeys = [
        "remainingQuota",
        "remainQuota",
        "remainingCredits",
        "remainingCredit",
        "availableCredits",
        "balance",
        "remaining",
        "availableAmount",
        "remainAmount",
        "totalSurplusValue",
        "TotalSurplusValue",
        "surplusValue",
        "SurplusValue",
        "cycleSurplusValue",
        "CycleSurplusValue",
    ]
    private static let subscriptionCountKeys = [
        "totalCount",
        "TotalCount",
        "subscriptionTotalNumber",
        "SubscriptionTotalNumber",
    ]
    private static let resetDateKeys = [
        "nextRefreshTime",
        "resetTime",
        "periodEndTime",
        "billingCycleEnd",
        "billCycleEndTime",
        "expireTime",
        "expirationTime",
        "endTime",
        "validEndTime",
        "instanceEndTime",
        "EndTime",
        "cycleEndTime",
        "CycleEndTime",
        "nearestExpireDate",
        "NearestExpireDate",
    ]

    private static func findSubscriptionSummary(in payload: [String: Any]) -> [String: Any]? {
        let quotaKeys = Set(Self.usedQuotaKeys + Self.totalQuotaKeys + Self.remainingQuotaKeys)
        let summaryKeys = quotaKeys.union(Self.subscriptionCountKeys)
        if let data = self.findFirstDictionary(
            forKeys: ["Data", "data", "successResponse", "success_response"], in: payload),
            !summaryKeys.isDisjoint(with: data.keys)
        {
            // A count-only envelope can wrap the actual quota in EquityList.
            return OneConsoleJSON.findObject(containingAnyOf: quotaKeys, in: data) ?? data
        }
        return OneConsoleJSON.findObject(containingAnyOf: summaryKeys, in: payload)
    }

    private static func findResetDate(in payload: [String: Any]) -> Date? {
        self.anyDate(for: self.resetDateKeys, in: payload) ??
            self.findFirstDate(forKeys: self.resetDateKeys, in: payload)
    }

    private static func payloadDiagnostics(payload: [String: Any]) -> String {
        let topKeys = payload.keys.sorted()
        let dataDict = self.findFirstDictionary(
            forKeys: ["Data", "data", "successResponse", "success_response"],
            in: payload)
        let dataKeys = dataDict?.keys.sorted() ?? []
        return "topKeys=\(topKeys.joined(separator: ",")) dataKeys=\(dataKeys.joined(separator: ","))"
    }

    private static func isLikelyLoginHTML(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8)?.lowercased() else { return false }
        return text.contains("<html") &&
            (text.contains("login") || text.contains("sign in") || text.contains("signin"))
    }

    private static func findFirstDictionary(forKeys keys: [String], in value: Any) -> [String: Any]? {
        OneConsoleJSON.findFirstValue(forExactKeys: keys, in: value, transform: { $0 as? [String: Any] })
    }

    private static func findFirstString(forKeys keys: [String], in value: Any) -> String? {
        OneConsoleJSON.findFirstValue(forExactKeys: keys, in: value, transform: OneConsoleJSON.string)
    }

    private static func findFirstInt(forKeys keys: [String], in value: Any) -> Int? {
        OneConsoleJSON.findFirstValue(forExactKeys: keys, in: value, transform: OneConsoleJSON.int)
    }

    private static func findFirstDate(forKeys keys: [String], in value: Any) -> Date? {
        OneConsoleJSON.findFirstValue(forExactKeys: keys, in: value, transform: self.parseDate)
    }

    private static func anyDouble(for keys: [String], in dict: [String: Any]) -> Double? {
        OneConsoleJSON.firstValue(forKeys: keys, in: dict, transform: self.parseDouble)
    }

    private static func anyDate(for keys: [String], in dict: [String: Any]) -> Date? {
        OneConsoleJSON.firstValue(forKeys: keys, in: dict, transform: OneConsoleJSON.date)
    }

    private static func parseDouble(_ raw: Any?) -> Double? {
        if let value = raw as? NSNumber { return value.doubleValue }
        if let value = OneConsoleJSON.string(raw) {
            let cleaned = value.replacingOccurrences(of: ",", with: "")
            return Double(cleaned)
        }
        return nil
    }

    private static func parseDate(_ raw: Any?) -> Date? {
        if let intValue = OneConsoleJSON.int(raw) {
            if intValue > 1_000_000_000_000 {
                return Date(timeIntervalSince1970: TimeInterval(intValue) / 1000)
            }
            if intValue > 1_000_000_000 {
                return Date(timeIntervalSince1970: TimeInterval(intValue))
            }
        }
        if let string = OneConsoleJSON.string(raw) {
            let formatter = ISO8601DateFormatter()
            if let date = formatter.date(from: string) {
                return date
            }
            let dateFormatter = DateFormatter()
            dateFormatter.locale = Locale(identifier: "en_US_POSIX")
            for format in ["yyyy-MM-dd", "yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss"] {
                dateFormatter.dateFormat = format
                if let date = dateFormatter.date(from: string) {
                    return date
                }
            }
        }
        return nil
    }

    private static func parseBool(_ raw: Any?) -> Bool? {
        if let value = raw as? Bool {
            return value
        }
        if let number = raw as? NSNumber {
            return number.boolValue
        }
        guard let string = OneConsoleJSON.string(raw)?.lowercased() else { return nil }
        switch string {
        case "true", "1", "yes", "active", "valid", "normal":
            return true
        case "false", "0", "no", "inactive", "invalid", "expired":
            return false
        default:
            return nil
        }
    }

    private static func extractCookieValue(name: String, from cookieHeader: String) -> String? {
        cookieHeader
            .split(separator: ";")
            .compactMap { part -> (String, String)? in
                let pieces = part.split(separator: "=", maxSplits: 1).map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard pieces.count == 2 else { return nil }
                return (pieces[0], pieces[1])
            }
            .first { $0.0 == name }?
            .1
    }

    private static func csrfToken(in cookieHeader: String) -> String? {
        self.extractCookieValue(name: "login_aliyunid_csrf", from: cookieHeader) ??
            self.extractCookieValue(name: "csrf", from: cookieHeader)
    }

    private static func cookieNamesDescription(from cookieHeader: String) -> String {
        let names = CookieHeaderNormalizer.pairs(from: cookieHeader)
            .map(\.name)
            .filter { !$0.isEmpty }
            .uniquedSorted()
        return names.isEmpty ? "none" : names.joined(separator: ",")
    }

    static func extractSECToken(from html: String) -> String? {
        let patterns = [
            #""secToken"\s*:\s*"([^"]+)""#,
            #""sec_token"\s*:\s*"([^"]+)""#,
            #"secToken['"]?\s*[:=]\s*['"]([^'"]+)['"]"#,
            #"sec_token['"]?\s*[:=]\s*['"]([^'"]+)['"]"#,
            // Aliyun's OneConsole shell embeds it inside `window.ALIYUN_CONSOLE_CONFIG` with an
            // upper-case, unquoted key: `SEC_TOKEN: "<token>"`. The lower-case patterns above miss it.
            #"SEC_TOKEN['"]?\s*[:=]\s*['"]([^'"]+)['"]"#,
        ]
        for pattern in patterns {
            if let token = OneConsoleSECTokenResolver.firstMatchGroup(pattern: pattern, in: html), !token.isEmpty {
                return token
            }
        }
        return nil
    }
}
