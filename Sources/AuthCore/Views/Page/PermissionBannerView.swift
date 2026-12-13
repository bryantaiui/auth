import SwiftUI

/// Inline amber approval card with one button per ACP `PermissionOption`.
struct PermissionBannerView: View {
    let request: PendingPermissionRequest
    var workspace: String?
    var onSelect: (String?) -> Void
    @State private var codexAnswers: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: request.isUserQuestion ? "questionmark.bubble.fill" : "exclamationmark.shield.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(request.isUserQuestion ? Theme.accent : Theme.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text(request.isUserQuestion ? "\(request.provider.displayName) has a question" : "\(request.provider.displayName) wants to \(verb)")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(request.title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(4)
                }
                Spacer()
                if request.isUserQuestion {
                    Text("Question")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.accent.opacity(0.14)))
                } else if let kind = request.kind {
                    Text(kind)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.warning)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.warningFill))
                }
            }
            if let warning = request.securityWarning, !warning.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.danger)
                        .padding(.top, 1)
                    Text(warning)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.danger.opacity(0.10)))
            }
            if request.hasUnverifiablePaths {
                Text("Argument paths could not be fully verified statically — review before approving.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.warning)
            }
            if let detail = request.detail {
                Text(detail)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .lineLimit(6)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.codeBackground))
            }
            if !request.locations.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(request.locations, id: \.self) { loc in
                        HStack(spacing: 5) {
                            Image(systemName: outside(loc) ? "exclamationmark.triangle.fill" : "doc")
                                .foregroundStyle(outside(loc) ? Theme.danger : Theme.textTertiary)
                            Text(loc).lineLimit(1).truncationMode(.middle)
                        }
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            if let questions = request.codexQuestions {
                ForEach(questions) { question in
                    let answer = Binding(get: { codexAnswers[question.id] ?? "" },
                                         set: { codexAnswers[question.id] = $0 })
                    VStack(alignment: .leading, spacing: 4) {
                        Text(question.prompt).font(Theme.font(12))
                        if question.secret {
                            SecureField("Answer", text: answer)
                        } else {
                            TextField("Answer", text: answer)
                            if !question.options.isEmpty {
                                Menu("Suggested answers") {
                                    ForEach(question.options, id: \.self) { option in
                                        Button(option) { answer.wrappedValue = option }
                                    }
                                }
                            }
                        }
                    }
                }
                HStack {
                    Button("Skip") { onSelect(nil) }
                    Button("Send Answers") {
                        let answers = codexAnswers.mapValues { ["answers": [$0]] }
                        if let data = try? JSONEncoder().encode(answers) {
                            onSelect(String(decoding: data, as: UTF8.self))
                        }
                    }
                    .disabled(codexAnswers.isEmpty)
                }
            }
            HStack(spacing: 8) {
                Spacer()
                ForEach(sortedOptions) { option in
                    Button { onSelect(option.optionId) } label: {
                        Text(option.name)
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(Capsule().fill(fill(option)))
                            .foregroundStyle(option.kind == "allow_once" ? Color.white : Theme.textPrimary)
                    }
                    .buttonStyle(.plain)
                }
                if request.options.isEmpty, request.codexQuestions == nil {
                    Button("Dismiss") { onSelect(nil) }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.warningFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.warning.opacity(0.5)))
    }

    private var verb: String {
        switch request.kind {
        case "edit": return "edit a file"
        case "delete": return "delete a file"
        case "execute": return "run a command"
        case "read": return "read a file"
        case "fetch": return "fetch from the web"
        case "move": return "move a file"
        default: return "use a tool"
        }
    }

    /// Reject options first (left), allow-always, then the primary allow-once (right).
    private var sortedOptions: [PermissionOptionInfo] {
        let rank: [String: Int] = ["reject_always": 0, "reject_once": 1, "allow_always": 2, "allow_once": 3]
        return request.options.sorted { (rank[$0.kind] ?? 1) < (rank[$1.kind] ?? 1) }
    }

    private func fill(_ o: PermissionOptionInfo) -> Color {
        switch o.kind {
        case "allow_once": return Theme.accent
        case "allow_always": return Theme.subtleFill
        default: return Theme.danger.opacity(0.14)
        }
    }

    private func outside(_ path: String) -> Bool {
        guard let workspace else { return false }
        return !WorkspaceController.isInside(WorkspaceController.canonicalPath(path, relativeTo: workspace),
                                             root: WorkspaceController.canonicalPath(workspace, relativeTo: nil))
    }
}
