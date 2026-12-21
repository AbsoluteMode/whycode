import SwiftUI

extension DiscussionMedia {
    static func footerHeight(for reference: String) -> CGFloat {
        if webURL(reference) != nil { return 54 }
        return DiscussionMedia(reference)?.footerHeight ?? 0
    }

    /// Keep a link distinct from a project file. No metadata request, redirect
    /// resolution, favicon download or URL handler runs while rendering the board.
    static func webURL(_ reference: String) -> URL? {
        let prefix = reference.prefix(8).lowercased()
        guard prefix == "https://" || prefix.hasPrefix("http://"), reference.utf8.count <= 4096,
              reference.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              reference.rangeOfCharacter(from: .init(charactersIn: #"<>"\^`{|}"#)) == nil,
              let parts = URLComponents(string: reference), parts.user == nil, parts.password == nil,
              let host = parts.encodedHost, validHost(host), let url = parts.url else { return nil }

        // URLComponents accepts an empty port, and reports nil for an overflowing one.
        let authority = reference.dropFirst((parts.scheme?.count ?? 0) + 3).prefix { !"/?#".contains($0) }
        guard !authority.contains("%"), !authority.contains("@") else { return nil }
        if authority.contains(":"), !authority.hasSuffix("]") {
            guard let port = parts.port, (1...65535).contains(port) else { return nil }
        }
        guard var clear = reference.removingPercentEncoding else { return nil }
        // Check escaped names and fragments, including a URL nested in a redirect.
        for _ in 0..<3 {
            guard clear.rangeOfCharacter(from: .controlCharacters) == nil, !clear.contains("\\"),
                  !containsCredentials(clear) else { return nil }
            guard clear.contains("%"), let next = clear.removingPercentEncoding, next != clear else { return url }
            clear = next
        }
        return nil
    }

    private static func validHost(_ host: String) -> Bool {
        if host.hasPrefix("["), host.hasSuffix("]") {
            var address = in6_addr()
            return inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &address) == 1
        }
        let name = host.hasSuffix(".") ? host.dropLast() : host[...]
        guard !name.isEmpty, name.utf8.count <= 253 else { return false }
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        if let last = labels.last, last.allSatisfy(\.isNumber) {
            var address = in_addr()
            return inet_pton(AF_INET, String(name), &address) == 1
        }
        return labels.allSatisfy { label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    private static let privateParameters: Set<String> = [
        "accesskey", "apikey", "auth", "authorization", "bearer", "code", "cookie", "credential",
        "jwt", "key", "passwd", "password", "privatekey", "session", "sessionid", "sig"
    ]

    private static func containsCredentials(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        if Consilium.Snapshot.credentials.firstMatch(in: text, range: range) != nil { return true }
        for item in text.split(whereSeparator: { "?#&;".contains($0) }).dropFirst() {
            guard let equal = item.firstIndex(of: "=") else { continue }
            let key = item[..<equal].lowercased().filter(\.isLetter)
            if privateParameters.contains(key) || key.hasSuffix("token") || key.hasSuffix("secret") ||
                key.hasSuffix("signature") || key.hasSuffix("credential") || key.hasSuffix("apikey") { return true }
        }
        return false
    }
}

/// The destination stays visible even if the agent or owner gave the pin a title.
struct DiscussionPinLabel: View {
    let icon: String
    let caption: String?
    let destination: String
    var marker: String?
    var unavailable = false

    private var title: String? {
        guard let value = caption?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value != destination else { return nil }
        if icon != "link" && value == (destination as NSString).deletingPathExtension { return nil }
        return value
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: unavailable ? "doc.badge.ellipsis" : icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(unavailable ? Color.secondary : Color.accentColor)
                .frame(width: 30, height: 30)
                .background(Color.accentColor.opacity(unavailable ? 0 : 0.1), in: .rect(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title ?? destination)
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
                if title != nil {
                    Text(verbatim: destination).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if let marker {
                Text(verbatim: marker).font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary).fixedSize()
            }
        }
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
    }
}

struct DiscussionLink: View {
    let url: URL
    let caption: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let domain = (parts?.host ?? url.host() ?? "") + (url.port.map { ":\($0)" } ?? "")
        Button { openURL(url) } label: {
            DiscussionPinLabel(icon: "link", caption: caption == url.absoluteString ? nil : caption, destination: domain)
                .frame(height: 46)
        }
        .controlStyle(ChoiceStyle())
        .help(url.absoluteString)
        .accessibilityAddTraits(.isLink)
        .accessibilityHint("Open in browser")
    }
}
