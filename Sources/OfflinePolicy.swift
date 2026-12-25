import Darwin

/// Install before creating NSApplication, opening history or launching GnuPG.
/// The policy applies to this process and its children. It cannot sandbox an
/// already-running GPG agent, other applications, or every macOS XPC service.
enum OfflinePolicy {
    // A fixed Seatbelt profile, never assembled from input or the environment.
    // Keep local Unix IPC for the GPG agent, keyboxd, pinentry and AppKit.
    // Exclude the resolver and common out-of-process networking brokers.
    private static let profile = #"""
    (version 1)
    (allow default)
    (deny network* system-socket)
    (allow network-bind network-inbound network-outbound
        (local unix-socket) (remote unix-socket))
    (deny network-outbound
        (literal "/private/var/run/mDNSResponder")
        (literal "/private/var/tmp/mDNSResponder")
        (regex #"^/private/var/folders/[^/]+/[^/]+/T/com\.apple\.mDNSResponder($|/)"))
    (deny mach-lookup
        (global-name "com.apple.dnssd.service"
                     "com.apple.mDNSResponder.control"
                     "com.apple.mDNSResponder_Helper"
                     "com.apple.mDNSResponderHelper"
                     "com.apple.private.mDNSResponder.shared-assist-cache"
                     "com.apple.SystemConfiguration.SCNetworkReachability"
                     "com.apple.networkd"
                     "com.apple.nsurlsessiond"
                     "com.apple.networkserviceproxy.fetch-token"
                     "com.apple.cfnetwork.AuthBrokerAgent"
                     "com.apple.cfnetwork.cfnetworkagent"))
    """#

    // sandbox_init is deprecated, and custom profiles are not a stable API.
    // Resolve only from Apple's sandbox library. A missing implementation or
    // rejected profile must stop startup, never fall back to unrestricted use.
    static func install() -> Bool {
        typealias Install = @convention(c) (UnsafePointer<CChar>, UInt64,
            UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32
        typealias Release = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void
        guard let library = dlopen("/usr/lib/system/libsystem_sandbox.dylib", RTLD_NOW | RTLD_LOCAL | RTLD_FIRST)
        else { return false }
        defer { dlclose(library) }
        guard let initialize = dlsym(library, "sandbox_init"),
              let release = dlsym(library, "sandbox_free_error") else { return false }
        var diagnostic: UnsafeMutablePointer<CChar>?
        let result = profile.withCString { unsafeBitCast(initialize, to: Install.self)($0, 0, &diagnostic) }
        if let diagnostic { unsafeBitCast(release, to: Release.self)(diagnostic) }
        return result == 0
    }
}
