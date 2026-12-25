import Foundation

// Pure input checks. Does not start an app or read the system clipboard.
@main
struct EditorCheck {
    @MainActor static func main() {
        let recipient = "-----BEGIN PGP PUBLIC KEY BLOCK-----\nsynthetic\n-----END PGP PUBLIC KEY BLOCK-----"
        let privateKey = "-----BEGIN PGP PRIVATE KEY BLOCK-----"
        let pem = "-----BEGIN ENCRYPTED PRIVATE KEY-----"
        let message = "-----BEGIN PGP MESSAGE-----\nsynthetic\n-----END PGP MESSAGE-----"
        for allow in [false, true] {
            precondition(PlainText.allowsPaste("Appointments at noon", publicKey: allow))
            precondition(PlainText.allowsPaste(message, publicKey: allow))
            precondition(!PlainText.allowsPaste(privateKey, publicKey: allow))
            precondition(!PlainText.allowsPaste(pem, publicKey: allow))
            precondition(!PlainText.allowsPaste(recipient + "\n" + privateKey, publicKey: allow))
            precondition(PlainText.allowsPaste(recipient, publicKey: allow) == allow)
        }
        print("PASS  Text input permits public armor only in recipient fields and rejects private armor.")
    }
}
