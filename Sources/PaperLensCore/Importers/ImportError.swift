import Foundation

public enum ImportError: Error, LocalizedError, Sendable {
    case invalidArxivID(String)
    case htmlUnavailable(String)
    case network(String)
    case parse(String)
    case unsupportedInput(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArxivID(let s): return L("No arXiv ID found: \(s)")
        case .htmlUnavailable(let id): return L("The arXiv HTML is not available (arxiv.org and ar5iv): \(id)")
        case .network(let s): return L("Network error: \(s)")
        case .parse(let s): return L("Couldn't read the page: \(s)")
        case .unsupportedInput(let s): return L("Not supported: \(s)")
        }
    }
}
