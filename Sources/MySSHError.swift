import Foundation

enum MySSHError: LocalizedError {
    case unavailable, oversized, invalidName, invalidText, timeout, operationTimeout, incompleteTransfer
    var errorDescription: String? {
        switch self {
        case .unavailable: return "连接不可用或正在忙碌"
        case .timeout: return "SSH 连接超时"
        case .operationTimeout: return "操作超时，远端结果未知，请核实后再试"
        case .incompleteTransfer: return "文件传输完整性校验失败，请核实远端文件"
        case .oversized: return "文件超过 5 MB 或大小未知"
        case .invalidName: return "文件名不合法"
        case .invalidText: return "不是 UTF-8 文本"
        }
    }
}
