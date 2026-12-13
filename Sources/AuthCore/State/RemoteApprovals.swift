import AppKit
import SwiftUI

struct ApprovalTicket: Codable, Equatable, Sendable {
    var id: UUID
    var provider: String
    var title: String
    var detail: String?
    var paths: [String]
    var choices: [String: String]

    init?(_ request: PendingPermissionRequest) {
        guard !request.isUserQuestion, request.kind != "question" else { return nil }
        let choices = request.options.filter { $0.kind == "allow_once" || $0.kind == "reject_once" }
        guard !choices.isEmpty else { return nil }
        id = request.id
        provider = request.provider.displayName
        title = request.title
        detail = request.detail
        paths = request.locations
        self.choices = ["allow": choices.first { $0.kind == "allow_once" }?.optionId,
                        "decline": choices.first { $0.kind == "reject_once" }?.optionId].compactMapValues { $0 }
    }
}

/// A local mailbox for a phone connected over the user's existing SSH session.
/// Auth never listens on a network port and publishes only while the user enables the mailbox.
@MainActor
final class RemoteApprovals: ObservableObject {
    struct Reply: Codable, Sendable { var id: UUID; var decision: String }
    enum MailboxError: LocalizedError {
        case insecureDirectory
        var errorDescription: String? { "The approval mailbox must be a private directory owned by your macOS user." }
    }

    @Published private(set) var directory: URL?
    private var timer: Task<Void, Never>?

    func start(root: URL, controller: WorkspaceController) throws {
        guard timer == nil else { return }
        let target = root.appendingPathComponent("Remote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let attr = try FileManager.default.attributesOfItem(atPath: target.path)
        guard attr[.type] as? FileAttributeType == .typeDirectory,
              (attr[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { throw MailboxError.insecureDirectory }
        directory = target
        timer = Task { [weak self, weak controller] in
            var last: [ApprovalTicket]?
            while !Task.isCancelled, let controller, self?.directory == target {
                let tickets = controller.pendingPermissions.compactMap(ApprovalTicket.init)
                let changed = last != tickets
                let replies = await Task.detached(priority: .utility) {
                    Self.exchange(in: target, tickets: changed ? tickets : nil)
                }.value
                guard !Task.isCancelled, self?.directory == target else { return }
                last = tickets
                for reply in replies {
                    guard let request = controller.pendingPermissions.first(where: { $0.id == reply.id }),
                          let ticket = ApprovalTicket(request),
                          let option = ticket.choices[reply.decision] else { continue }
                    controller.resolvePermission(reply.id, optionId: option)
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    nonisolated static func exchange(in directory: URL, tickets: [ApprovalTicket]?) -> [Reply] {
        let fm = FileManager.default
        if let tickets {
            let url = directory.appendingPathComponent("requests.json")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(tickets) { try? data.write(to: url, options: .atomic) }
        }
        let reply = directory.appendingPathComponent("reply.json")
        let consumed = directory.appendingPathComponent("reply-\(UUID().uuidString).json")
        guard (try? fm.attributesOfItem(atPath: reply.path)[.type] as? FileAttributeType) == .typeRegular,
              (try? fm.moveItem(at: reply, to: consumed)) != nil else { return [] }
        defer { try? fm.removeItem(at: consumed) }
        guard let handle = try? FileHandle(forReadingFrom: consumed) else { return [] }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4097), data.count <= 4096,
              let decoded = try? JSONDecoder().decode(Reply.self, from: data) else { return [] }
        return [decoded]
    }
}

struct RemoteApprovalsControl: View {
    @EnvironmentObject private var controller: WorkspaceController
    @ObservedObject var mailbox: RemoteApprovals
    @State private var instructions = false

    var body: some View {
        HStack {
            Button(mailbox.directory == nil ? "Enable SSH Approvals" : "SSH Instructions") {
                if mailbox.directory != nil { instructions = true }
                else {
                    do {
                        try mailbox.start(root: controller.store.root, controller: controller)
                        instructions = true
                    } catch { controller.showToast(error.localizedDescription, isError: true) }
                }
            }
            if mailbox.directory != nil { Button("Turn Off") { mailbox.stop() } }
        }
        .font(.caption)
        .popover(isPresented: $instructions) {
            if let directory = mailbox.directory {
                let path = WorkspaceController.shellQuote(directory.path)
                let commands = """
                cd -- \(path)
                cat requests.json
                printf '%s\\n' '{"id":"REQUEST_UUID","decision":"allow"}' > reply.tmp
                mv reply.tmp reply.json
                """
                VStack(alignment: .leading, spacing: 9) {
                    Text("Approve from an SSH session").font(.headline)
                    Text("Connect from your phone to this Mac with your own SSH account. Review the command and paths in requests.json before replying. Use allow or decline as listed on the ticket. Auth accepts one-time decisions only.")
                    Text(commands).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button("Copy Commands") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(commands, forType: .string)
                    }
                }.padding(16).frame(width: 460)
            }
        }
    }
}
