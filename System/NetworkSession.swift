//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import Foundation

actor DownloadThrottle {
    static let shared = DownloadThrottle()

    private var limit: Int64 = 0
    private var available = 0.0
    private var last = ContinuousClock.now

    func setLimit(_ bytesPerSecond: Int64) {
        limit = max(0, bytesPerSecond)
        available = 0
        last = .now
    }

    func consume(_ bytes: Int) async {
        guard limit > 0 else { return }
        refill()
        available -= Double(bytes)
        // Re-check the limit each turn: switching to unlimited mid-wait must release the waiters.
        while available < 0, limit > 0, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(min(-available / Double(limit), 0.5)))
            refill()
        }
    }

    private func refill() {
        let now = ContinuousClock.now
        available = min(Double(limit), available + Double(limit) * last.duration(to: now).seconds)
        last = now
    }
}

public enum NetworkSession {
    public static let shared: URLSession = make()

    public static func ephemeral() -> URLSession { make(configuration: .ephemeral) }

    private static func make(configuration: URLSessionConfiguration = .default) -> URLSession {
        _ = URLProtocol.registerClass(ThrottledURLProtocol.self)
        var protocolClasses: [AnyClass] = [ThrottledURLProtocol.self]
        protocolClasses.append(contentsOf: configuration.protocolClasses ?? [])
        configuration.protocolClasses = protocolClasses
        return URLSession(configuration: configuration)
    }
}

private final class ThrottledURLProtocol: URLProtocol, URLSessionDataDelegate, @unchecked Sendable {
    private static let marker = "ru.lysnet.MacOlama.ThrottledURLProtocol"

    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private let stateLock = NSLock()
    private var stopped = false

    private var isStopped: Bool { stateLock.withLock { stopped } }

    override class func canInit(with request: URLRequest) -> Bool {
        guard ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "") else { return false }
        return URLProtocol.property(forKey: marker, in: request) == nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let configuration = URLSessionConfiguration.default
        configuration.protocolClasses = (configuration.protocolClasses ?? []).filter { $0 != Self.self }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        let mutableRequest = (request as NSURLRequest).mutableCopy() as! NSMutableURLRequest
        URLProtocol.setProperty(true, forKey: Self.marker, in: mutableRequest)
        self.session = session
        dataTask = session.dataTask(with: mutableRequest as URLRequest)
        dataTask?.resume()
    }

    override func stopLoading() {
        stateLock.withLock { stopped = true }
        dataTask?.cancel()
        session?.invalidateAndCancel()
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard !isStopped else {
            completionHandler(.cancel)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !isStopped else { return }
        let delivered = DispatchSemaphore(value: 0)
        Task {
            await DownloadThrottle.shared.consume(data.count)
            delivered.signal()
        }
        delivered.wait()
        guard !isStopped else { return }
        client?.urlProtocol(self, didLoad: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !isStopped else { return }
        if let error {
            client?.urlProtocol(self, didFailWithError: error)
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
        session.finishTasksAndInvalidate()
    }
}
