import SwiftUI

// MARK: - [MCL] M5 remote interaction DTOs

struct MCLPendingInteractions: Codable, Equatable, Sendable {
    let approvals: [MCLRemoteApprovalRequest]
    let questions: [MCLRemoteQuestionRequest]
}

struct MCLRemoteApprovalRequest: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let sessionId: String
    let toolName: String
    let callId: String?
    let reason: String?
    let displayReason: [String: String]?
    let expiresAt: Double?
}

struct MCLRemoteQuestionOption: Codable, Equatable, Sendable {
    let label: String
    let description: String?
}

struct MCLRemoteQuestionItem: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let question: String
    let detail: String?
    let header: String?
    let options: [MCLRemoteQuestionOption]?
    let multiSelect: Bool?
}

struct MCLRemoteQuestionRequest: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let sessionId: String
    let questions: [MCLRemoteQuestionItem]
    let expiresAt: Double?
}

struct MCLRemoteQuestionAnswerItem: Codable, Equatable, Sendable {
    let id: String
    let selected: [String]
    let custom: String?
}

// MARK: - Global approval / ask_user overlay

/// [MCL] M5: shown above the root NavigationStack whenever the Host has a tool
/// approval or ask_user request pending for this paired phone. Only explicit
/// allow-once / reject is offered; closing or backgrounding the phone lets the
/// Host fall back to the desktop UI after its bounded wait.
struct MCLRemoteInteractionOverlay: View {
    @ObservedObject private var connection = MCLConnectionController.shared

    var body: some View {
        Group {
            if let approval = connection.pendingApprovals.first {
                backdrop { MCLRemoteApprovalCard(request: approval) }
                    .id(approval.id)
            } else if let question = connection.pendingQuestions.first {
                backdrop { MCLRemoteQuestionCard(request: question) }
                    .id(question.id)
            }
        }
    }

    @ViewBuilder
    private func backdrop<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture {}
            content()
                .padding(.horizontal, 24)
        }
    }
}

private struct MCLRemoteApprovalCard: View {
    let request: MCLRemoteApprovalRequest
    @ObservedObject private var connection = MCLConnectionController.shared
    @ObservedObject private var runtime = MCLRuntimeState.shared
    @State private var submitting = false
    @State private var errorText: String?

    private var sessionTitle: String? {
        (runtime.workspaces.flatMap(\.sessions) + runtime.ungroupedSessions)
            .first(where: { $0.id == request.sessionId })?.title
    }

    private var reasonText: String? {
        MCLRemoteSessionSupport.localizedDisplayReason(request.displayReason) ?? request.reason
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(.orange)
                Text(String(localized: "mcl_remote_approval_title"))
                    .font(.headline)
                Spacer(minLength: 0)
            }
            if let sessionTitle {
                Text(sessionTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(request.toolName)
                .font(.system(.callout, design: .monospaced).weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if let reasonText, !reasonText.isEmpty {
                Text(reasonText)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(String(localized: "mcl_remote_interaction_fallback_hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                Button(role: .destructive) {
                    answer("rejected")
                } label: {
                    Text(String(localized: "deny"))
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(submitting)

                Button {
                    answer("allowed-once")
                } label: {
                    if submitting {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 44)
                    } else {
                        Text(String(localized: "allow_once"))
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(submitting)
            }
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        }
    }

    private func answer(_ decision: String) {
        guard !submitting else { return }
        submitting = true
        errorText = nil
        Task { @MainActor in
            do {
                try await connection.answerRemoteApproval(id: request.id, decision: decision)
                MCLRemoteLog.info("Approval", "approval answered tool=\(request.toolName) decision=\(decision)")
            } catch {
                let message = MCLRemoteSessionSupport.localizedMessage(for: error)
                MCLRemoteLog.warn("Approval", "approval answer failed tool=\(request.toolName) error=\(message)")
                errorText = message
                if message == String(localized: "mcl_remote_interaction_expired") {
                    connection.dismissPendingApproval(id: request.id)
                }
            }
            submitting = false
        }
    }
}

private struct MCLRemoteQuestionCard: View {
    let request: MCLRemoteQuestionRequest
    @ObservedObject private var connection = MCLConnectionController.shared
    @State private var selected: [String: [String]] = [:]
    @State private var customAnswers: [String: String] = [:]
    @State private var submitting = false
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.bubble.fill")
                    .foregroundStyle(.blue)
                Text(String(localized: "mcl_remote_question_title"))
                    .font(.headline)
                Spacer(minLength: 0)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(request.questions) { question in
                        questionView(question)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 440)
            if let errorText {
                Text(errorText)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(String(localized: "mcl_remote_interaction_fallback_hint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                submit()
            } label: {
                if submitting {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 44)
                } else {
                    Text(String(localized: "mcl_remote_question_submit"))
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(submitting)
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        }
    }

    @ViewBuilder
    private func questionView(_ question: MCLRemoteQuestionItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let header = question.header, !header.isEmpty {
                Text(header)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(question.question)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = question.detail, !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let options = question.options, !options.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                        optionRow(question, option)
                    }
                }
            }
            TextField(
                String(localized: "mcl_remote_question_custom_placeholder"),
                text: Binding(
                    get: { customAnswers[question.id] ?? "" },
                    set: { customAnswers[question.id] = $0 }
                ),
                axis: .vertical
            )
            .lineLimit(1...4)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func optionRow(_ question: MCLRemoteQuestionItem, _ option: MCLRemoteQuestionOption) -> some View {
        let isSelected = (selected[question.id] ?? []).contains(option.label)
        return Button {
            toggle(question, option.label)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label)
                        .foregroundStyle(.primary)
                    if let description = option.description, !description.isEmpty {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ question: MCLRemoteQuestionItem, _ label: String) {
        if question.multiSelect == true {
            var current = selected[question.id] ?? []
            if let index = current.firstIndex(of: label) {
                current.remove(at: index)
            } else {
                current.append(label)
            }
            selected[question.id] = current
        } else {
            selected[question.id] = [label]
        }
    }

    private func submit() {
        guard !submitting else { return }
        var answers: [MCLRemoteQuestionAnswerItem] = []
        for question in request.questions {
            let chosen = selected[question.id] ?? []
            let custom = customAnswers[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !chosen.isEmpty || !custom.isEmpty else {
                errorText = String(localized: "mcl_remote_question_required")
                return
            }
            answers.append(MCLRemoteQuestionAnswerItem(
                id: question.id,
                selected: chosen,
                custom: custom.isEmpty ? nil : custom
            ))
        }
        submitting = true
        errorText = nil
        Task { @MainActor in
            do {
                try await connection.answerRemoteQuestion(id: request.id, answers: answers)
                MCLRemoteLog.info("Approval", "question answered count=\(answers.count)")
            } catch {
                let message = MCLRemoteSessionSupport.localizedMessage(for: error)
                MCLRemoteLog.warn("Approval", "question answer failed error=\(message)")
                errorText = message
                if message == String(localized: "mcl_remote_interaction_expired") {
                    connection.dismissPendingQuestion(id: request.id)
                }
            }
            submitting = false
        }
    }
}
