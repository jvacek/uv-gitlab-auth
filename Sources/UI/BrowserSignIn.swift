import AppKit
import AuthenticationServices
import Core

/// Runs a sign-in in the browser, where the user may already be signed in to GitLab.
@MainActor
enum BrowserSignIn {
    /// Held while the browser is open; the system doesn't keep the session alive by itself.
    private static var session: ASWebAuthenticationSession?
    private static let presenter = Presenter()

    /// The OAuth token, or nil when the user closed the browser sheet or a sign-in is already open.
    static func run(_ signIn: SignIn) async throws -> String? {
        // A second session would replace the first, whose caller would then wait forever.
        guard session == nil else { return nil }
        defer { session = nil }
        let callback: URL? = try await withCheckedThrowingContinuation { continuation in
            // The handler may also run when start fails, and a continuation resumes only once.
            var resumed = false
            func finish(_ result: Result<URL?, Error>) {
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }
            let session = ASWebAuthenticationSession(
                url: signIn.authorizeURL, callbackURLScheme: OAuthApp.callbackScheme
            ) { url, error in
                if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    finish(.success(nil))
                } else if let error {
                    finish(.failure(error))
                } else {
                    finish(.success(url))
                }
            }
            session.presentationContextProvider = presenter
            self.session = session
            if !session.start() {
                finish(.failure(AppError(message: "macOS couldn't open the sign-in page.")))
            }
        }
        guard let callback else { return nil }
        return try await signIn.token(callback: callback)
    }

    private final class Presenter: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            MainActor.assumeIsolated { NSApp.keyWindow ?? NSApp.windows.first ?? NSWindow() }
        }
    }
}
