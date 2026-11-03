import Foundation

public enum ImportError: Error, LocalizedError, Sendable {
    case invalidArxivID(String)
    case htmlUnavailable(String)
    case network(String)
    case parse(String)
    case unsupportedInput(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArxivID(let s): return "arXiv id를 찾을 수 없습니다: \(s)"
        case .htmlUnavailable(let id): return "arXiv HTML을 받을 수 없습니다 (arxiv.org, ar5iv 모두): \(id)"
        case .network(let s): return "네트워크 오류: \(s)"
        case .parse(let s): return "파싱 오류: \(s)"
        case .unsupportedInput(let s): return "지원하지 않는 입력: \(s)"
        }
    }
}
