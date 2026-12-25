import SwiftUI

struct ProcessedMessage: Sendable {
    let value: String
    var primary: String?
    var signature: MessageSignature?
}

extension GPG {
    func receive(_ input: String, from contact: Conversation?) throws -> ProcessedMessage {
        let reply = try readMessage(message: input, contactKey: contact?.publicKey, expectedSigner: contact?.fingerprint)
        try ContentPolicy.check(reply.text, input)
        switch reply.signature {
        case .unavailable:
            throw AppIssue("Unable to verify the signature. Check the sender’s public key in local GPG.")
        case .invalid:
            throw AppIssue("Signature invalid, expired or revoked. This message was not added. Ask for a fresh signed copy.")
        case .different(let fp):
            throw AppIssue("Signed by another key (…\(fp.suffix(12))). Check the sender and open the correct chat.")
        default:
            return ProcessedMessage(value: reply.text, primary: reply.primary, signature: reply.signature)
        }
    }
}

extension Workspace {
    func signingIdentity(for outgoing: Bool) throws -> String? {
        guard outgoing && signOutgoing else { return nil }
        guard let selectedProfile, installedProfiles.contains(selectedProfile) else {
            throw AppIssue("Select an available private key to sign, or turn signing off.")
        }
        return selectedProfile
    }
}

struct SignatureSummary: View {
    var outgoing: Bool
    var signedBy: String?
    var signature: MessageSignature?
    var contact: Conversation?
    var compact = false

    private var details: (String, Color, String) {
        if outgoing {
            if let signedBy { return ("Signed & encrypted", .blueInk, "Signed using " + signedBy) }
            return ("Encrypted", .muted, "Sent without a signature.")
        }
        switch signature {
        case .valid(let signer):
            if let contact, contact.fingerprint == signer, contact.isVerified {
                return ("Signature verified", .success, "Valid signature from the fingerprint you checked.\n" + signer)
            }
            if let contact, !contact.isOwn, !contact.fingerprint.isEmpty, contact.fingerprint != signer {
                return ("Different signer", .warning, signer)
            }
            return ("Signed · …" + signer.suffix(12), .blueInk, "Valid signature. Check this fingerprint with the sender.\n" + signer)
        case .unsigned: return ("Unsigned", .muted, "There’s no signature to authenticate the sender.")
        case .unavailable: return ("Signature unverified", .warning, "GPG couldn’t validate a unique signing key. Confirm the sender independently.")
        case .different(let signer): return ("Different signer", .warning, signer)
        case .invalid: return ("Invalid signature", .danger, "Don’t rely on this message.")
        case nil: return ("Sender unverified", .muted, "This saved message has no signature result.")
        }
    }
    var body: some View {
        let (label, color, detail) = details
        if compact && outgoing {
            Image(systemName: signedBy == nil ? "lock" : "signature")
                .font(.system(size: 11)).foregroundStyle(color)
                .accessibilityLabel(label).help(label + " · " + detail)
        } else if compact, case .valid(let signer) = signature,
                  contact?.isVerified == true && contact?.fingerprint == signer {
            Image(systemName: "checkmark.shield.fill").font(.system(size: 12)).foregroundStyle(color)
                .accessibilityLabel(label).help(label + " · " + detail)
        } else {
            Text(label).font(.system(size: compact ? 11.5 : 12, weight: compact ? .regular : .semibold))
                .foregroundStyle(color).help(detail)
        }
    }
}
