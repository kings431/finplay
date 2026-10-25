import Foundation
import UIKit

/// The server's push socket: other apps' commands to this one (Play on), and SyncPlay. One
/// connection per signed-in account, kept up with keep-alives and reconnected when it drops.
final class LiveSocket: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    typealias Handler = (_ type: String, _ data: Any?) -> Void

    private var task: URLSessionWebSocketTask?
    private var session: URLSession!
    private var url: URL?
    private var keepAlive: Timer?
    private var retry: TimeInterval = 1
    private var wanted = false
    private var handlers: [UUID: Handler] = [:]
    private(set) var connected = false
    var onOpen: () -> Void = {}

    override init() {
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, wanted, !connected else { return }
            retry = 1
            open()
        }
    }

    @discardableResult
    func subscribe(_ handler: @escaping Handler) -> UUID {
        let id = UUID()
        handlers[id] = handler
        return id
    }

    func start(url: URL) {
        guard self.url != url || !wanted else { return }
        stop()
        self.url = url
        wanted = true
        retry = 1
        open()
    }

    func stop() {
        wanted = false
        connected = false
        keepAlive?.invalidate()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        url = nil
    }

    func send(_ object: [String: Any]) {
        guard connected, let data = try? JSONSerialization.data(withJSONObject: object), let text = String(data: data, encoding: .utf8) else { return }
        task?.send(.string(text)) { _ in }
    }

    // MARK: Connection

    private func open() {
        guard let url else { return }
        task?.cancel()
        let made = session.webSocketTask(with: url)
        task = made
        made.resume()
        listen(made)
    }

    private func listen(_ socketTask: URLSessionWebSocketTask) {
        socketTask.receive { [weak self] result in
            guard let self, task === socketTask else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message { handle(text) }
                else if case .data(let data) = message, let text = String(data: data, encoding: .utf8) { handle(text) }
                listen(socketTask)
            case .failure:
                dropped()
            }
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = object["MessageType"] as? String else { return }
        if type == "ForceKeepAlive" {
            let seconds = (object["Data"] as? Double) ?? 60
            keepAlive?.invalidate()
            keepAlive = Timer.scheduledTimer(withTimeInterval: max(5, seconds / 2), repeats: true) { [weak self] _ in self?.send(["MessageType": "KeepAlive"]) }
        }
        for handler in handlers.values { handler(type, object["Data"]) }
    }

    private func dropped() {
        connected = false
        keepAlive?.invalidate()
        guard wanted else { return }
        let delay = retry
        retry = min(30, retry * 2)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, wanted, !connected else { return }
            open()
        }
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard webSocketTask === task else { return }
        connected = true
        retry = 1
        onOpen()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard webSocketTask === task else { return }
        dropped()
    }
}
