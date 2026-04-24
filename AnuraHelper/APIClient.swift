import Foundation

enum Region: Int, Codable {
    case china = 0
    case international = 1
    
    var host: String {
        switch self {
        case .china:
            return "https://api.prod.deepaffex.cn"
        default:
            return "https://api.as-east.deepaffex.ai"
        }
    }
    
    var name: String {
        switch self {
        case .china:
            return Localized("region_china")
        default:
            return Localized("region_international")
        }
    }
    
    var tag: String {
        return "\(rawValue)"
    }
}

// MARK: - HTTP Method Enum
enum HTTPMethod: String {
    case get = "GET"
    case post = "POST"
}

// MARK: - APIRequest Struct
struct APIRequest {
    let url: URL
    let method: HTTPMethod
    let headers: [String: String]?
    let parameters: [String: Any]?
    
    init(url: URL, method: HTTPMethod = .get, headers: [String: String]? = nil, parameters: [String: Any]? = nil) {
        self.url = url
        self.method = method
        self.headers = headers
        self.parameters = parameters
    }
}

extension APIClient {
    static func getStudies() async throws -> [String: [StudyResponse]] {
        // Snapshot users on MainActor to avoid concurrent access.
        let users = await MainActor.run { SharedUsers }

        var studiesDic = [String: [StudyResponse]]()
        var errors = [Error]()
        await withTaskGroup(of: Result<(String, [StudyResponse]), Error>.self) { group in
            for user in users {
                group.addTask {
                    do {
                        let studies = try await APIClient.getStudies(orgName: user.orgName, region: user.region, limit: 20)
                        return .success((user.orgName + "\(user.region.rawValue)", studies))
                    } catch {
                        return .failure(error)
                    }
                }
            }
            for await result in group {
                switch result {
                case .success(let (orgName, studies)):
                    studiesDic[orgName] = studies
                case .failure(let error):
                    errors.append(error)
                }
            }
        }
        if !errors.isEmpty {
            throw errors.first!
        }
        return studiesDic
    }

    static func updateStudies(_ studyDic: inout [String: [StudyResponse]], _ billingDateDic: [String: Date]? = nil, _ startDate: Date?, _ endDate: Date?, progress: @escaping () -> Void) async throws {
        var dateStr: String? = nil
        var endDateStr: String? = nil
        if let startDate = startDate { dateStr = startDate.toUTCString() }
        if let endDate = endDate { endDateStr = endDate.toUTCString() }

        // Build lookup map on MainActor once.
        let userByKey: [String: User] = await MainActor.run {
            Dictionary(uniqueKeysWithValues: SharedUsers.map { ($0.key, $0) })
        }

        for (key, studies) in studyDic {
            var updatedStudies: [StudyResponse] = studies
            let startDateStr = billingDateDic?[key]?.toUTCString() ?? dateStr
            let region = userByKey[key]?.region ?? .china
            let orgName = userByKey[key]?.orgName ?? ""

            var nextIndex = 0
            try await withThrowingTaskGroup(of: (Int, Int?, Int?).self) { group in
                // 先启动最多N个任务
                while nextIndex < min(2, studies.count) {
                    let index = nextIndex
                    let study = studies[index]
                    group.addTask {
                        let info = try await APIClient.getMeasurementInfo(orgName: orgName, region: region, studyID: study.ID, date: startDateStr, endDate: endDateStr, progress: progress)
                        return (index, info.successCount, info.failCount)
                    }
                    nextIndex += 1
                }

                // 每有一个任务完成就补充一个新任务
                for try await (index, successCount, failCount) in group {
                    if let count = successCount {
                        updatedStudies[index].totalSuccessMeasurements = count
                    }
                    if let count = failCount {
                        updatedStudies[index].totalFailMeasurements = count
                    }
                    if nextIndex < studies.count {
                        let indexToAdd = nextIndex
                        let study = studies[indexToAdd]
                        group.addTask {
                            let info = try await APIClient.getMeasurementInfo(orgName: orgName, region: region, studyID: study.ID, date: startDateStr, endDate: endDateStr, progress: progress)
                            return (indexToAdd, info.successCount, info.failCount)
                        }
                        nextIndex += 1
                    }
                }
            }
            studyDic[key] = updatedStudies
        }
    }
}

// MARK: - APIClient Extension (Login)
extension APIClient {
    static func login(email: String, password: String, org: String, region: Region) async throws -> LoginResponse {
        let body: [String: Any] = [
            "Email": email,
            "Password": password,
            "Identifier": org,
            "TokenExpiresIn": 3600 * 24
        ]
        let data = try await APIClient.shared.sendRequest(
            urlString: region.host + "/organizations/auth",
            method: .post,
            urlParameters: nil,
            body: body,
            headers: nil
        )
        return try JSONDecoder().decode(LoginResponse.self, from: data)
    }

    /// Renew an access token using a refresh token.
    /// Body must include both current Token and RefreshToken.
    static func renewToken(token: String, refreshToken: String, region: Region) async throws -> LoginResponse {
        let body: [String: Any] = [
            "Token": token,
            "RefreshToken": refreshToken
        ]
        let data = try await APIClient.shared.sendRequest(
            urlString: region.host + "/auths/renew",
            method: .post,
            urlParameters: nil,
            body: body,
            headers: nil
        )
        return try JSONDecoder().decode(LoginResponse.self, from: data)
    }
        
    static func getStudies(orgName: String, region: Region, limit: Int) async throws -> [StudyResponse] {
        let urlParameters: [String: Any] = ["Limit": limit]
        
        let data = try await APIClient.shared.sendRequestWithTokenRefresh(
            urlString: region.host + "/studies",
            method: .get,
            urlParameters: urlParameters,
            body: nil,
            headers: authHeader(orgName + region.tag),
            key: orgName + region.tag
        )
        return try JSONDecoder().decode([StudyResponse].self, from: data)
    }
    
    static func getMeasurements(orgName: String, region: Region, studyID: String, statusID: String? = nil, date: String? = nil, endDate: String? = nil) async throws -> [MeasurementResponse] {
        return try await getMeasurementsWithRetry(orgName: orgName, region: region, studyID: studyID, statusID: statusID, date: date, endDate: endDate, retryCount: 0)
    }
    
    /// 带重试的 getMeasurements：仅在 GET 且解码失败时重试，最多 3 次，指数退避 + 抖动
    private static func getMeasurementsWithRetry(orgName: String, region: Region, studyID: String, statusID: String? = nil, date: String? = nil, endDate: String? = nil, retryCount: Int) async throws -> [MeasurementResponse] {
        do {
            var urlParameters: [String: Any] = ["Limit": 1,
                                                "StudyID": studyID]
            if let date = date { urlParameters["Date"] = date }
            if let endDate = endDate { urlParameters["EndDate"] = endDate }
            if let statusID = statusID { urlParameters["StatusID"] = statusID }
            let data = try await APIClient.shared.sendRequestWithTokenRefresh(
                urlString: region.host + "/organizations/measurements",
                method: .get,
                urlParameters: urlParameters,
                body: nil,
                headers: await authHeader(orgName + region.tag),
                key: orgName + region.tag
            )
            return try JSONDecoder().decode([MeasurementResponse].self, from: data)
        } catch {
            // Retry only on idempotent GETs and only for decoding errors.
            let maxRetries = 3
            let isIdempotent = true // this API call is GET

            guard isIdempotent,
                  (error is DecodingError),
                  retryCount < maxRetries else {
                throw error
            }

            // Exponential backoff: 250ms * 2^n + jitter(0...100ms)
            let baseDelayMs: UInt64 = 250
            let jitterMs: UInt64 = UInt64.random(in: 0...100)
            let delayMs = (baseDelayMs << UInt64(retryCount)) + jitterMs

            // Log distinct decode failures (avoid hammering silently).
            NSLog("[APIClient] DecodingError in getMeasurements (attempt %d/%d). Backing off %dms. Error: %@",
                  retryCount + 1,
                  maxRetries,
                  delayMs,
                  String(describing: error))

            try await Task.sleep(nanoseconds: delayMs * 1_000_000)

            return try await getMeasurementsWithRetry(
                orgName: orgName,
                region: region,
                studyID: studyID,
                statusID: statusID,
                date: date,
                endDate: endDate,
                retryCount: retryCount + 1
            )
        }
    }
    
    static func getMeasurementInfo(orgName: String, region: Region, studyID: String, date: String? = nil, endDate: String? = nil, progress: @escaping () -> Void) async throws -> MeasurementInfo {
        let totalMeasurements = try await getMeasurements(orgName: orgName, region: region, studyID: studyID, date: date, endDate: endDate)
        progress()
        let completeMeasurements = try await getMeasurements(orgName: orgName, region: region, studyID: studyID, statusID: "COMPLETE", date: date, endDate: endDate)
        progress()
        let partialMeasurements = try await getMeasurements(orgName: orgName, region: region, studyID: studyID, statusID: "PARTIAL", date: date, endDate: endDate)
        progress()
        let totalCount = totalMeasurements.first?.TotalCount ?? 0
        let completeCount = completeMeasurements.first?.TotalCount ?? 0
        let partialCount = partialMeasurements.first?.TotalCount ?? 0
        let successCount = completeCount + partialCount
        let failCount = totalCount - successCount
        return MeasurementInfo(orgName: orgName, studyID: studyID, successCount: successCount, failCount: failCount)
    }

    
    static func authHeader(_ key: String) async throws -> [String: String] {
        // Read access token from Keychain.
        let token = try AccessTokenStore.load(for: key)
        guard let token, !token.isEmpty else {
            throw NSError(domain: "APIClient", code: -4, userInfo: [NSLocalizedDescriptionKey: "未找到对应组织的授权Token"])
        }
        return ["Authorization": "Bearer \(token)"]
    }
}

/// Error type that preserves HTTP status codes so refresh logic can depend on 401/403
/// rather than brittle message parsing.
struct HTTPStatusError: LocalizedError {
    let statusCode: Int
    let message: String
    let responseData: Data?
    let url: URL?

    var errorDescription: String? { message }

    var isUnauthorized: Bool { statusCode == 401 || statusCode == 403 }
}

// MARK: - Token refresh coordination
actor TokenRefreshCoordinator {
    static let shared = TokenRefreshCoordinator()
    private var inFlight: [String: Task<Void, Error>] = [:]

    /// Ensures only one refresh happens at a time per `key`.
    func refreshIfNeeded(for key: String, operation: @escaping @Sendable () async throws -> Void) async throws {
        if let existing = inFlight[key] {
            try await existing.value
            return
        }
        let task = Task {
            try await operation()
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        try await task.value
    }
}

// MARK: - APIClient Class
class APIClient {
    static let shared = APIClient()
    private init() {}

    func request(_ apiRequest: APIRequest, completion: @escaping (Result<Data, Error>) -> Void) {
        var requestURL = apiRequest.url
        var request: URLRequest

        if apiRequest.method == .get, let params = apiRequest.parameters {
            var urlComponents = URLComponents(url: apiRequest.url, resolvingAgainstBaseURL: false)
            urlComponents?.queryItems = params.map { key, value in
                URLQueryItem(name: key, value: "\(value)")
            }
            if let urlWithParams = urlComponents?.url {
                requestURL = urlWithParams
            }
        }
        request = URLRequest(url: requestURL)
        request.httpMethod = apiRequest.method.rawValue
        request.httpShouldHandleCookies = false // 禁用 cookies

        apiRequest.headers?.forEach { key, value in
            request.setValue(value, forHTTPHeaderField: key)
        }

        if apiRequest.method == .post, let params = apiRequest.parameters {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: params, options: [])
        }

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            guard let data = data else {
                completion(.failure(NSError(domain: "APIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "No data"])))
                return
            }

            // Preserve HTTP status code for reliable auth refresh decisions.
            if let http = response as? HTTPURLResponse {
                let code = http.statusCode
                // Treat any non-2xx as an error (even if body isn't ErrorResponse).
                if !(200...299).contains(code) {
                    // Prefer server-provided error body message.
                    if let errorResponse = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
                        var errorMsg = errorResponse.Message
                        if errorMsg.isEmpty {
                            errorMsg = "发生错误：\(errorResponse.Code)"
                        }
                        completion(.failure(HTTPStatusError(statusCode: code,
                                                           message: errorMsg,
                                                           responseData: data,
                                                           url: requestURL)))
                        return
                    }
                    completion(.failure(HTTPStatusError(statusCode: code,
                                                       message: HTTPURLResponse.localizedString(forStatusCode: code),
                                                       responseData: data,
                                                       url: requestURL)))
                    return
                }
            }

            // Backward compatible: if server returns an ErrorResponse with 2xx (unusual), still treat as error.
            if let errorResponse = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
                var errorMsg = errorResponse.Message
                if errorMsg.isEmpty {
                    errorMsg = "发生错误：\(errorResponse.Code)"
                }
                let apiError = NSError(domain: "APIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: errorMsg])
                completion(.failure(apiError))
                return
            }

            completion(.success(data))
        }
        task.resume()
    }
    
    /// 对外公开的简化方法，支持url、请求类型、url参数、body、headers
    func sendRequest(
        urlString: String,
        method: HTTPMethod = .get,
        urlParameters: [String: Any]? = nil,
        body: [String: Any]? = nil,
        headers: [String: String]? = nil,
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        guard var urlComponents = URLComponents(string: urlString) else {
            completion(.failure(NSError(domain: "APIClient", code: -2, userInfo: [NSLocalizedDescriptionKey: "Invalid URL string"])))
            return
        }
        if let urlParameters = urlParameters {
            urlComponents.queryItems = urlParameters.map { key, value in
                URLQueryItem(name: key, value: "\(value)")
            }
        }
        guard let url = urlComponents.url else {
            completion(.failure(NSError(domain: "APIClient", code: -3, userInfo: [NSLocalizedDescriptionKey: "Failed to build URL with parameters"])))
            return
        }
        let parameters: [String: Any]? = (method == .get) ? nil : body
        let apiRequest = APIRequest(url: url, method: method, headers: headers, parameters: parameters)
        self.request(apiRequest, completion: completion)
    }
    
    // MARK: - Async sendRequest
    func sendRequest(
        urlString: String,
        method: HTTPMethod = .get,
        urlParameters: [String: Any]? = nil,
        body: [String: Any]? = nil,
        headers: [String: String]? = nil
    ) async throws -> Data {
        return try await withCheckedThrowingContinuation { continuation in
            self.sendRequest(
                urlString: urlString,
                method: method,
                urlParameters: urlParameters,
                body: body,
                headers: headers
            ) { result in
                switch result {
                case .success(let data):
                    continuation.resume(returning: data)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }
    
    // MARK: - Async sendRequest with token refresh
    func sendRequestWithTokenRefresh(
        urlString: String,
        method: HTTPMethod = .get,
        urlParameters: [String: Any]? = nil,
        body: [String: Any]? = nil,
        headers: [String: String]? = nil,
        key: String
    ) async throws -> Data {
        return try await sendRequestWithTokenRefresh(
            urlString: urlString,
            method: method,
            urlParameters: urlParameters,
            body: body,
            headers: headers,
            key: key,
            didRefresh: false
        )
    }

    /// Internal helper: ensure a single refresh attempt per request to avoid refresh loops.
    private func sendRequestWithTokenRefresh(
        urlString: String,
        method: HTTPMethod,
        urlParameters: [String: Any]?,
        body: [String: Any]?,
        headers: [String: String]?,
        key: String,
        didRefresh: Bool
    ) async throws -> Data {
        do {
            return try await sendRequest(
                urlString: urlString,
                method: method,
                urlParameters: urlParameters,
                body: body,
                headers: headers
            )
        } catch {
            // Only attempt refresh ONCE per request.
            guard didRefresh == false else { throw error }

            // Only attempt token refresh on explicit HTTP 401/403.
            guard let httpErr = error as? HTTPStatusError, httpErr.isUnauthorized else {
                throw error
            }

            let user: User? = await MainActor.run {
                SharedUsers.first(where: { $0.key == key })
            }
            guard let user else { throw error }

            // Ensure refresh is serialized per org key to avoid duplicate renews.
            try await TokenRefreshCoordinator.shared.refreshIfNeeded(for: key) {
                // Refresh token must come from Keychain.
                let refreshTokenOpt = try RefreshTokenStore.load(for: user.key)
                guard let refreshToken = refreshTokenOpt, !refreshToken.isEmpty else {
                    throw NSError(domain: "APIClient", code: -5, userInfo: [NSLocalizedDescriptionKey: "Refresh token missing. Please log in again."])
                }

                // Current access token must come from Keychain as well.
                let currentTokenOpt = try AccessTokenStore.load(for: user.key)
                let currentToken = currentTokenOpt ?? ""

                // IMPORTANT: Never re-auth with password here. Renew only via refresh-token endpoint.
                let renewResponse = try await APIClient.renewToken(token: currentToken, refreshToken: refreshToken, region: user.region)

                if !renewResponse.RefreshToken.isEmpty {
                    try AccessTokenStore.save(renewResponse.Token, for: user.key)
                    try RefreshTokenStore.save(renewResponse.RefreshToken, for: user.key)
                } else if !renewResponse.Token.isEmpty {
                    try AccessTokenStore.save(renewResponse.Token, for: user.key)
                }
            }

            // Retry original request exactly once (with refreshed Keychain token).
            let refreshedHeaders = try await APIClient.authHeader(key)
            return try await sendRequestWithTokenRefresh(
                urlString: urlString,
                method: method,
                urlParameters: urlParameters,
                body: body,
                headers: refreshedHeaders,
                key: key,
                didRefresh: true
            )
        }
    }
}

// MARK: - APIClient Extension (Session Validation)
extension APIClient {
    /// Lightweight token validation for session resume.
    /// - Returns: true if the token is valid and API is reachable; false otherwise.
    static func validateSession(key: String) async -> Bool {
        let user: User? = await MainActor.run {
            SharedUsers.first(where: { $0.key == key })
        }
        guard let user else { return false }
        do {
            let headers = try await authHeader(key)
            let _ = try await APIClient.shared.sendRequestWithTokenRefresh(
                urlString: user.region.host + "/studies",
                method: .get,
                urlParameters: ["Limit": 1],
                body: nil,
                headers: headers,
                key: key
            )
            return true
        } catch {
            return false
        }
    }
}