import Foundation
struct JarvisConfig {
    var maxParallelAgents = 1
    var agentModel = ""
    var agentEffort = ""
    var agentTimeoutMinutes: Double = 5
    var verifyAtEnd = true
    var autoCloseReview = true
    var autoCloseModel = ""
    static let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jarvis-banco-dati")
    static let reportsDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jarvis-banco-reports")
}
enum Log { static var quiet = false; static func write(_ s: String) { if !quiet { print("LOG", s) } } }
enum Persona {
    static func agentPrompt(workspace: String, honorific h: String = "Signore") -> String { "agente" }
    static func verifierPrompt(workspace: String) -> String { "verifica" }
}
enum ClaudeBridge {
    static func settingsJSON(hookCommand: String, config: JarvisConfig) -> String { "{}" }
    static func mcpConfig(port: UInt16, token: String, agentId: String) -> String { "{}" }
    static func environment(port: UInt16, token: String) -> [String: String] { ProcessInfo.processInfo.environment }
}
