//
//  Fetch.swift
//  Transi
//
//  Created by magic_sk on 18/02/2024.
//

import Foundation
import OSLog

extension Logger {
    /// The board's live connection. Notices and errors persist, so a tester's sysdiagnose carries them; filter it with
    /// `log show --predicate 'subsystem == "eu.magicsk.Transi"'`.
    static let board = Logger(subsystem: "eu.magicsk.Transi", category: "board")
    /// Failed requests, by host and path only: queries can hold the traveler's position.
    static let network = Logger(subsystem: "eu.magicsk.Transi", category: "network")
}

let G_USER_AGENT =
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"

private let sharedJsonDecoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return decoder
}()

func fetchData<T: Decodable & Sendable>(
    request: URLRequest, type: T.Type, completion: @escaping (Result<T, Error>) -> Void
) {
    URLSession.shared.dataTask(with: request) { data, response, error in
        func fail(_ error: Error) {
            // Host and path only: the query can hold the traveler's position.
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            Logger.network.error(
                "\(request.url?.host ?? "", privacy: .public)\(request.url?.path ?? "", privacy: .public) failed (HTTP \(status, privacy: .public)): \(error.localizedDescription, privacy: .public)"
            )
            DispatchQueue.main.async {
                completion(.failure(error))
            }
        }

        if let error = error {
            return fail(error)
        }

        guard let data = data else {
            return fail(NSError(domain: "fetchData", code: -3, userInfo: ["message": "No data received!"]))
        }

        do {
            let decoded = try sharedJsonDecoder.decode(type, from: data)
            DispatchQueue.main.async {
                completion(.success(decoded))
            }
        } catch {
            #if DEBUG
            print(error)
            #endif
            fail(error)
        }
    }
    .resume()
}

/// Seconds our server gets before a request that has a fallback source gives up (URLSession waits 60 s by default).
let MAGIC_API_FALLBACK_TIMEOUT: TimeInterval = 10

func fetchMagicApi<T: Decodable & Sendable>(
    endpoint: String, type: T.Type, timeout: TimeInterval? = nil, completion: @escaping (Result<T, Error>) -> Void
) {
    var request = URLRequest(url: URL(string: "\(GlobalController.magicApiBaseUrl)\(endpoint)")!)
    if let timeout { request.timeoutInterval = timeout }
    fetchData(request: request, type: type, completion: completion)
}

func fetchBApiPost<T: Decodable & Sendable>(
    endpoint: String, jsonBody: Data, type: T.Type, timeout: TimeInterval? = nil,
    completion: @escaping (Result<T, Error>) -> Void
) {
    var request = URLRequest(url: URL(string: "\(GlobalController.bApiBaseUrl)\(endpoint)")!)
    if let timeout { request.timeoutInterval = timeout }
    request.httpMethod = "POST"
    request.setValue("\(String(describing: jsonBody.count))", forHTTPHeaderField: "Content-Length")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(S_USER_AGENT, forHTTPHeaderField: "User-Agent")
    request.setValue(GlobalController.bApiKey, forHTTPHeaderField: "x-api-key")
    request.httpBody = jsonBody

    fetchData(request: request, type: type, completion: completion)
}

func fetchBApi<T: Decodable & Sendable>(
    endpoint: String, type: T.Type, timeout: TimeInterval? = nil, completion: @escaping (Result<T, Error>) -> Void
) {
    // print(endpoint)
    var request = URLRequest(url: URL(string: "\(GlobalController.bApiBaseUrl)\(endpoint)")!)
    if let timeout { request.timeoutInterval = timeout }
    request.setValue(S_USER_AGENT, forHTTPHeaderField: "User-Agent")
    request.setValue(GlobalController.bApiKey, forHTTPHeaderField: "x-api-key")

    fetchWithSession(request: request, type: type, completion: completion)
}

func fetchRApiPost<T: Decodable & Sendable>(
    endpoint: String, jsonBody: Data, type: T.Type, completion: @escaping (Result<T, Error>) -> Void
) {
    // print(endpoint, String(data: jsonBody, encoding: .utf8) ?? "")
    var request = URLRequest(url: URL(string: "\(GlobalController.rApiBaseUrl)\(endpoint)")!)
    request.httpMethod = "POST"
    request.setValue("\(String(describing: jsonBody.count))", forHTTPHeaderField: "Content-Length")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(S_USER_AGENT, forHTTPHeaderField: "User-Agent")
    request.setValue(GlobalController.rApiKey, forHTTPHeaderField: "x-api-key")
    request.httpBody = jsonBody

    fetchWithSession(request: request, type: type, completion: completion)
}

/// Sends `request` in the B-API session, which can block up to 10 s while one starts, so call it off the main thread.
private func fetchWithSession<T: Decodable & Sendable>(
    request: URLRequest, type: T.Type, completion: @escaping (Result<T, Error>) -> Void
) {
    var request = request
    let session = GlobalController.getSessionToken()
    request.setValue(session, forHTTPHeaderField: "x-session")
    fetchData(request: request, type: type) { result in
        // ponytail: the server rejects an expired session like a bad request, so a reply it refused drops the session
        // that request used and the next request starts a new one; check the status code if that ever drops good
        // sessions. Without a session there is none to drop, and clearing it would wake a startup still in flight.
        if case let .failure(error) = result, !(error is URLError), !session.isEmpty,
            GlobalController.sessionToken == session
        {
            GlobalController.sessionToken = ""
        }
        completion(result)
    }
}

func fetchIApi<T: Decodable & Sendable>(
    endpoint: String, type: T.Type, completion: @escaping (Result<T, Error>) -> Void
) {
    #if DEBUG
    print(endpoint)
    #endif
    var request = URLRequest(url: URL(string: "\(GlobalController.iApiBaseUrl)\(endpoint)")!)
    request.setValue(G_USER_AGENT, forHTTPHeaderField: "User-Agent")

    fetchData(request: request, type: type, completion: completion)
}

/// Trains leaving `stop`, with ŽSR's live delays, on the main thread: none away from railway stations. Our API
/// refuses while ŽSR has no live trains; a `URLError` means it wasn't reached.
func fetchTrains(
    at stop: Stop, timeout: TimeInterval? = nil, completion: @escaping (Result<[TrainDeparture], Error>) -> Void
) {
    guard stop.type == "train" else { return completion(.success([])) }
    fetchMagicApi(
        endpoint: "/trains/departures/\(stop.id)", type: TrainDeparturesResponse.self, timeout: timeout
    ) { result in
        completion(result.map(\.departures))
    }
}
