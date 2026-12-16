import Foundation
struct JarvisConfig {
    var maxParallelAgents = 1
    var agentModel = ""
    var agentEffort = ""
    var agentTimeoutMinutes: Double = 5
    var verifyAtEnd = true
    static let reportsDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jarvis-banco-reports")
}
enum Log { static var quiet = false; static func write(_ s: String) { if !quiet { print("LOG", s) } } }
enum Persona {
    static func agentPrompt(workspace: String, honorific h: String = "Signore") -> String { "agente" }
    static func verifierPrompt(workspace: String) -> String { "verifica" }
}
enum ClaudeBridge {
    static func settingsJSON(hookCommand: String, config: JarvisConfig) -> String { "{}" }
    static func environment(port: UInt16, token: String) -> [String: String] { ProcessInfo.processInfo.environment }
}
