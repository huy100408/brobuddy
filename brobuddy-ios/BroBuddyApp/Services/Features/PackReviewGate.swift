#if os(macOS)
import Foundation

extension PackReview {
    /// Only PackReviewSheet's explicit Install callback supplies this pin. The
    /// server still owns expiry, the binding to the reviewed bytes and approval.
    func accepts(confirmation: String?, installed: [String]) -> Bool {
        confirmation == pack.sha256 && !reviewId.isEmpty && !pack.id.isEmpty &&
        pack.sha256.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil &&
        !installed.contains(pack.id)
    }
}
#endif
