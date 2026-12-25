import AppKit

enum ChatFeedback {
    case working(String)
    case success(String)
    case failure(String)
}

extension Workspace {
    func chatDestination(for thread: Conversation) -> Conversation? {
        if !thread.isOwn && !thread.fingerprint.isEmpty { return thread }
        if let chosen = chatRecipients[thread.id] {
            return conversations.first { $0.id == chosen }
        }
        return thread.isOwn ? thread : nil
    }

    func setChatDraft(_ text: String, in id: UUID) {
        guard readingID == id, !busy else { return }
        guard !ContentPolicy.containsKey(text) else {
            reportChat(.failure("Keep key blocks out of the message editor."))
            return
        }
        chatDrafts[id] = text.isEmpty ? nil : text
        chatFeedback = nil
    }

    func reportChat(_ feedback: ChatFeedback) {
        chatFeedbackTask?.cancel()
        chatFeedback = feedback
        if case .success = feedback {
            chatFeedbackTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { return }
                self?.chatFeedback = nil
            }
        }
    }

    // Process only deliberate paste gestures in the active editor. Never poll
    // the pasteboard or splice ciphertext into an unfinished plaintext draft.
    func chatPaste(in thread: Conversation) -> String? {
        guard !busy, currentThread?.id == thread.id, browsing else { return nil }
        guard let pasted = clipboard.string(forType: .string), !pasted.isEmpty else {
            reportChat(.failure("The clipboard has no text to paste."))
            return nil
        }
        if pasted.contains("-----BEGIN PGP PRIVATE KEY BLOCK") {
            reportChat(.failure(GPG.privateWarning))
        } else if pasted.contains("-----BEGIN PGP MESSAGE") || pasted.contains("-----END PGP MESSAGE") {
            let armor = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            guard armor.hasPrefix("-----BEGIN PGP MESSAGE-----\n"), armor.hasSuffix("\n-----END PGP MESSAGE-----"),
                  armor.utf8.count <= GPG.armorLimit else {
                reportChat(.failure("Paste a single complete PGP message, including both boundary lines, up to 2 MB."))
                return nil
            }
            if messages.contains(where: { !$0.outgoing && $0.armor.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\r\n", with: "\n") == armor }) {
                reportChat(.success("This message is already in the chat."))
                return nil
            }
            processChat(armor, outgoing: false, thread: thread)
        } else if pasted.contains("-----BEGIN PGP PUBLIC KEY BLOCK") {
            reportChat(.failure("Use New Conversation to add a public key."))
        } else {
            return pasted
        }
        return nil
    }

    func sendChat(in thread: Conversation) {
        guard !busy, browsing, currentThread?.id == thread.id, let text = chatDrafts[thread.id],
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if text.contains("-----BEGIN PGP PRIVATE KEY BLOCK") {
            reportChat(.failure(GPG.privateWarning))
        } else if ContentPolicy.containsKey(text) {
            reportChat(.failure("Use New Conversation to add a public key."))
        } else if text.contains("-----BEGIN PGP MESSAGE") || text.contains("-----END PGP MESSAGE") {
            reportChat(.failure("Paste the complete encrypted message separately to decrypt it."))
        } else {
            processChat(text, outgoing: true, thread: thread)
        }
    }

    private func processChat(_ input: String, outgoing: Bool, thread: Conversation) {
        let destination = chatDestination(for: thread)
        guard !outgoing || destination != nil else {
            reportChat(.failure("Choose the recipient’s public key first."))
            return
        }
        if outgoing, let destination, !isCurrentRecipient(destination) { return }
        guard !locked, history != nil else {
            reportChat(.failure("History is unavailable. Reopen the conversation and try again."))
            return
        }
        let signer: String?
        do { signer = try signingIdentity(for: outgoing) }
        catch { reportChat(.failure(error.localizedDescription)); return }
        let source = !thread.isOwn && !thread.fingerprint.isEmpty ? thread : nil
        let op = UUID(), id = thread.id, gpg = engine, token = session
        chatOperation = op
        reportChat(.working(outgoing ? "Encrypting…" : "Decrypting…"))
        Task {
            defer { if chatOperation == op { chatOperation = nil } }
            do {
                let processed = try await Task.detached(priority: .userInitiated) {
                    if outgoing, let destination {
                        guard let publicKey = destination.publicKey ?? (try? gpg.export(fingerprint: destination.fingerprint)) else {
                            throw AppIssue("Key unavailable in GPG. Paste this contact’s public key again in New Conversation.")
                        }
                        return ProcessedMessage(value: try gpg.encrypt(message: input, publicKey: publicKey,
                            expectedFingerprint: destination.fingerprint, signingFingerprint: signer))
                    }
                    return try gpg.receive(input, from: source)
                }.value
                guard token == session, !locked, let history, chatOperation == op, browsing, currentThread?.id == id else { return }
                let value = processed.value
                if !outgoing { try checkReceivingProfile(processed.primary) }
                let message = SavedMessage(outgoing: outgoing, text: outgoing ? input : value, armor: outgoing ? value : input,
                                           signature: processed.signature, signedBy: signer)
                if outgoing, !copyText(value) {
                    reportChat(.failure("Clipboard unavailable. Your draft is still here. Try again."))
                    return
                }
                do {
                    try history.append(message, to: id)
                } catch {
                    let note = outgoing ? "Encrypted and copied, but not saved. " : "Couldn’t save this reply. "
                    reportChat(.failure(note + error.localizedDescription))
                    return
                }
                if outgoing { chatDrafts[id] = nil }
                messages.append(message)
                if let index = allThreads.firstIndex(where: { $0.id == id }) {
                    var updated = allThreads.remove(at: index)
                    updated.count += 1
                    updated.updated = message.date
                    allThreads.insert(updated, at: 0)
                }
                if outgoing {
                    reportChat(.success(signer == nil ? "Encrypted and copied to the clipboard." : "Signed, encrypted and copied."))
                } else {
                    reportChat(.success("Decrypted and added to the chat."))
                }
            } catch {
                guard chatOperation == op, readingID == id else { return }
                reportChat(.failure(error.localizedDescription))
            }
        }
    }
}
