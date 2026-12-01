//
//  Fetch.swift
//  Transi
//
//  Created by magic_sk on 18/02/2024.
//

import Foundation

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
    URLSession.shared.dataTask(with: request) { data, _, error in
        if let error = error {
            DispatchQueue.main.async {
                completion(.failure(error))
            }
            return
        }

        guard let data = data else {
            DispatchQueue.main.async {
                completion(
                    .failure(
                        NSError(
                            domain: "fetchData", code: -3, userInfo: ["message": "No data received!"])))
            }
            return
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
            DispatchQueue.main.async {
                completion(.failure(error))
            }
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
    request.setValue(GlobalController.getSessionToken(), forHTTPHeaderField: "x-session")

    fetchData(request: request, type: type, completion: completion)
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
    request.setValue(GlobalController.getSessionToken(), forHTTPHeaderField: "x-session")
    request.httpBody = jsonBody

    fetchData(request: request, type: type, completion: completion)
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
