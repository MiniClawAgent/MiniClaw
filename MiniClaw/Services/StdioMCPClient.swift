import Foundation

// MARK: - 本地 STDIO MCP 客户端（本工程显式不支持）

/// 本地 STDIO MCP 客户端。
///
/// **当前工程只发布 iOS 版，而 iOS 沙箱禁止 App 拉起任意子进程**，所以 STDIO 传输
/// （`command` + `args` 型 MCP 服务器）在本工程里一律返回「平台不支持」，UI 侧也不应
/// 提供该选项。这不是临时占位，而是有意的现状声明。
///
/// 为什么不保留一份 macOS 实现（2026-11-21 审计 D6/D11 的结论）：
/// 旧实现从未在 macOS 目标上编译过（`callTool` 里引用了未声明的 `object`），且有两个硬缺陷：
/// 1. 30s 超时分支把等待中的 continuation 从表里删掉却没有 `resume`，而
///    `withThrowingTaskGroup` 必须等所有子任务结束才返回 ⇒ `rpc()` 不是超时，而是**永久挂起**；
/// 2. `shutdown()` 只发 SIGTERM、不关管道、不 `waitUntilExit`，不理会信号的子进程会变孤儿，
///    fd 也会泄漏。
/// 保留一段「看起来能用、实际编不过/会挂死」的代码比没有更危险，因此这里退化为显式桩。
///
/// 将来要做 macOS / 命令行版时，按本文件的协议重写：
/// - 超时用「移除 waiter 时先 `resume(throwing:)`」或 `withCheckedThrowingContinuation` + 取消回调；
/// - 关闭顺序：close(stdin) → terminate → 500ms 后 SIGKILL → `waitUntilExit()`，并加 `deinit` 兜底；
/// - 必须补 macOS 目标的构建校验与进程回收测试，否则不允许合并。
actor StdioMCPClient: MCPClientProtocol {
    private let server: MCPServerConfig
    private let bearerToken: String?

    init(server: MCPServerConfig, bearerToken: String?) {
        self.server = server
        self.bearerToken = bearerToken
    }

    func listTools() async throws -> [MCPRemoteToolDefinition] {
        throw MCPClientError.unsupported(String(localized: "mcp_stdio_unsupported"))
    }

    func callTool(name: String, arguments: [String: MCPJSONValue]) async throws -> MCPToolCallResult {
        throw MCPClientError.unsupported(String(localized: "mcp_stdio_unsupported"))
    }

    func shutdown() async {}
}
