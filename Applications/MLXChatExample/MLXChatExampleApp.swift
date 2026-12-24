//
//  MLXChatExampleApp.swift
//  MLXChatExample
//
//  Created by İbrahim Çetin on 20.04.2025.
//

import SwiftUI
import Network
import MLXLMCommon

@main
struct MLXChatExampleApp: App {
    @State private var mlxService = MLXService()
    @State private var apiServer: LocalAPIServer?

    var body: some Scene {
        WindowGroup {
            ChatView(viewModel: ChatViewModel(mlxService: mlxService))
                .task {
                    if apiServer == nil {
                        let server = LocalAPIServer(mlxService: mlxService)
                        server.start(port: 8080)
                        apiServer = server
                    }
                }
        }
    }
}

@Observable
final class LocalAPIServer {
    private var listener: NWListener?
    private let mlxService: MLXService

    init(mlxService: MLXService) {
        self.mlxService = mlxService
    }

    func start(port: UInt16 = 8080) {
        do {
            let params = NWParameters.tcp
            listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            listener?.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            listener?.start(queue: .global(qos: .userInitiated))
        } catch {
            print("Ошибка запуска сервера: \(error)")
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data, let requestString = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }

            let parts = requestString.components(separatedBy: "\r\n\r\n")
            guard parts.count > 1, let bodyData = parts[1].data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
                  let messages = json["messages"] as? [[String: Any]],
                  let lastPrompt = messages.last?["content"] as? String else {
                self.sendHTTPResponse(connection: connection, status: "400 Bad Request", body: "{\"error\":\"Invalid JSON\"}")
                return
            }

            Task {
                let reply = await self.generateReply(prompt: lastPrompt)
                let responseObj: [String: Any] = [
                    "choices": [
                        ["message": ["role": "assistant", "content": reply]]
                    ]
                ]
                let responseData = (try? JSONSerialization.data(withJSONObject: responseObj)) ?? Data()
                let responseJSON = String(data: responseData, encoding: .utf8) ?? "{}"
                self.sendHTTPResponse(connection: connection, status: "200 OK", body: responseJSON)
            }
        }
    }

    private func generateReply(prompt: String) async -> String {
        // Если свойство контейнера в MLXService называется иначе, скорректируем после проверки Services/MLXService.swift
        let mirror = Mirror(reflecting: mlxService)
        guard let container = mirror.children.first(where: { $0.value is ModelContainer })?.value as? ModelContainer else {
            return "Сначала выберите и загрузите модель в интерфейсе приложения на iPad"
        }

        do {
            return try await container.perform { context in
                let input = try await context.processor.prepare(input: .init(prompt: prompt))
                let result = try MLXLMCommon.generate(input: input, parameters: .init(), context: context) { tokens in
                    return tokens.count >= 512 ? .stop : .more
                }
                return result.output
            }
        } catch {
            return "Ошибка генерации: \(error.localizedDescription)"
        }
    }

    private func sendHTTPResponse(connection: NWConnection, status: String, body: String) {
        let response = "HTTP/1.1 \(status)\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
