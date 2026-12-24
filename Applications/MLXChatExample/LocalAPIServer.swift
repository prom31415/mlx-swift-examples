import Foundation
import Network
import MLXLLM
import MLXLMCommon

@Observable
final class LocalAPIServer {
    private var listener: NWListener?
    private let evaluator: LLMEvaluator
    var statusText: String = "Сервер остановлен"

    init(evaluator: LLMEvaluator) {
        self.evaluator = evaluator
    }

    func start(port: UInt16 = 8080) {
        do {
            let params = NWParameters.tcp
            listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            listener?.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            listener?.start(queue: .global(qos: .userInitiated))
            statusText = "Сервер запущен на порту \(port)"
        } catch {
            statusText = "Ошибка запуска: \(error.localizedDescription)"
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data, let requestString = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }

            // Извлекаем JSON-тело после пустой строки HTTP-заголовков
            let parts = requestString.components(separatedBy: "\r\n\r\n")
            guard parts.count > 1, let bodyData = parts[1].data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
                  let messages = json["messages"] as? [[String: String]],
                  let lastPrompt = messages.last?["content"] else {
                self.sendHTTPResponse(connection: connection, status: "400 Bad Request", body: "{\"error\":\"Invalid JSON\"}")
                return
            }

            Task {
                // Вызываем генерацию через штатный механизм MLXChatExample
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
        // Используем загруженный контейнер модели из LLMEvaluator
        guard let container = await evaluator.modelContainer else {
            return "Модель еще не загружена в интерфейсе iPad"
        }
        do {
            let result = try await container.perform { context in
                let input = try await context.processor.prepare(input: .init(prompt: prompt))
                return try MLXLMCommon.generate(input: input, parameters: .init(), context: context) { tokens in
                    return tokens.count >= 512 ? .stop : .more
                }
            }
            return result.output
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
