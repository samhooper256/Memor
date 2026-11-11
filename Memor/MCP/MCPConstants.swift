import Foundation

enum MCPConstants {
    /// The loopback port the in-app listener binds; the `memor-mcp` helper
    /// (a separate target with its own copy) connects to it.
    static let port: Int = 51745
}

extension Notification.Name {
    static let memorDidChangeDatabase = Notification.Name("com.sam.Memor.didChangeDatabase")
}
