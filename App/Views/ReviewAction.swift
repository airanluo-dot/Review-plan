import StudyStore
import SwiftUI

/// The reader shows one compact control. Work proportional to the review
/// history is delayed until a single block's popover is actually presented.
struct ReviewAction: View {
    let session: Session
    let block: UUID
    @State private var open = false

    var body: some View {
        Button {
            session.showBlock(block)
            open = true
        } label: {
            Image(systemName: "calendar.badge.checkmark")
        }
        .accessibilityIdentifier("review." + block.uuidString)
        .accessibilityLabel("记录复习")
        .help("记录复习并查看下次建议时间")
        .popover(isPresented: $open) {
            ReviewPopover(session: session, block: block) { open = false }
        }
    }
}

extension VaultReviewEvent.Result {
    var feedback: String {
        switch self {
        case .again: "再来一次"
        case .hard: "费力"
        case .good: "记住了"
        case .easy: "轻松"
        }
    }
}

struct ReviewPopover: View {
    let session: Session
    let block: UUID
    let close: () -> Void

    var body: some View {
        let events = session.personal.reviews(for: block)
        let practice = session.learning.english.blockPractice(block)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("这次复习怎么样？").font(.headline)
                Spacer()
                Button("关闭", systemImage: "xmark.circle.fill", action: close)
                    .buttonStyle(.plain).labelStyle(.iconOnly)
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("review.close")
            }
            if !events.isEmpty || !practice.isEmpty {
                if let due = try? ReviewMemory.project(events + practice)[block]?.due {
                    Label(
                        "建议下次复习  " + due.formatted(date: .abbreviated, time: .shortened),
                        systemImage: "calendar"
                    )
                    .accessibilityIdentifier("review.next")
                }
                if !practice.isEmpty {
                    Text("建议时间计入本机英语练习 \(practice.count) 次。").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                HStack {
                    Text("已复习 \(events.count) 次").font(.subheadline.bold())
                        .accessibilityIdentifier("review.count")
                    Spacer()
                    Button("完整历史") {
                        close()
                        Task { @MainActor in
                            await Task.yield()
                            guard session.ready, !session.closing, session.panel == nil else { return }
                            session.panel = .review(block)
                        }
                    }
                    .buttonStyle(.link).accessibilityIdentifier("review.history")
                }
                ForEach(events.prefix(3)) { item in
                    HStack {
                        Text(item.result.feedback)
                        Spacer()
                        Text(item.date.formatted(date: .abbreviated, time: .shortened))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }.accessibilityElement(children: .combine)
                }
            }
            ReviewFeedback(session: session, block: block) { _ in close() }
            ReviewStorageLabel(session: session, event: events.first)
        }
        .font(.body).foregroundStyle(.primary).padding(18).frame(width: 348)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("review.popover")
    }
}

struct ReviewFeedback: View {
    let session: Session
    let block: UUID
    let saved: (VaultReviewEvent) -> Void
    @State private var retry: VaultReviewEvent?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
            if let retry {
                Button("重试保存「\(retry.result.feedback)」") { record(retry) }
            } else {
                HStack {
                    ForEach(VaultReviewEvent.Result.allCases, id: \.self) { result in
                        Button(result.feedback) {
                            record(.init(subjectID: block, role: "block", date: Date(), result: result))
                        }
                        .accessibilityIdentifier("review.result." + result.rawValue)
                    }
                }
            }
        }
        .buttonStyle(.bordered).disabled(session.busy != nil)
    }

    private func record(_ event: VaultReviewEvent) {
        failure = nil
        session.recordReview(event) { error in
            if let error {
                retry = event
                failure = error
            } else {
                saved(event)
            }
        }
    }
}

/// The library phase is live; the event receipt is scoped to one commit.
/// A pending edit cannot inherit the previous event's confirmation.
struct ReviewStorageLabel: View {
    let session: Session
    let event: VaultReviewEvent?
    @State private var receipt: ReviewReceipt?
    @State private var readFailed = false

    private struct Lookup: Equatable {
        let event: VaultReviewEvent
        let binding: UUID
        let commit: String
    }

    private var lookup: Lookup? {
        guard let event, let cloud = session.cloud, cloud.canUseAccount, !cloud.needsLogin,
            let binding = cloud.binding, binding.personal.progress, let commit = binding.confirmedCommit,
            cloud.summary?.reviewDelivery(for: event) != .queued
        else { return nil }
        return Lookup(event: event, binding: binding.id, commit: commit)
    }

    var body: some View {
        let key = lookup
        let model = session.cloud
        let state = model?.summary?.reviewDelivery(for: event, receipt: key == nil ? nil : receipt) ?? .local
        Label(description(state, model), systemImage: icon(state, model))
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("review.storage")
            .task(id: key) {
                receipt = nil
                readFailed = false
                guard let key, let library = session.library else { return }
                do {
                    let verified = try await library.reviewReceipt(for: key.event)
                    guard !Task.isCancelled, session.library === library, lookup == key else { return }
                    receipt = verified
                } catch {
                    if !Task.isCancelled, lookup == key { readFailed = true }
                }
            }
    }

    private func icon(_ state: ReviewDelivery, _ cloud: CloudModel?) -> String {
        guard let cloud, state != .local else { return "lock" }
        switch cloud.phase {
        case .offline, .paused, .disconnected, .authorization, .conflict, .blocked, .rateLimited:
            return cloud.icon
        default:
            switch state {
            case .allowed, .local: return "lock.icloud"
            case .queued: return "icloud.and.arrow.up"
            case .unconfirmed: return "clock"
            case .confirmed: return "checkmark.icloud"
            }
        }
    }

    private func description(_ state: ReviewDelivery, _ cloud: CloudModel?) -> String {
        if let cloud, cloud.summary == nil {
            return cloud.problem == nil ? "本机保存，正在核对同步范围" : "本机保存，无法核对同步范围"
        }
        guard let cloud, let binding = cloud.binding else {
            return "本机保存，未开启复习记录同步"
        }
        let storage: String
        switch state {
        case .local: return "本机保存，未开启复习记录同步"
        case .allowed: storage = "本机保存，允许同步到私有仓库"
        case .queued: storage = "最近一条已存本机，已排队"
        case .unconfirmed: storage = readFailed ? "最近一条已存本机，无法核对云端" : "最近一条已存本机，云端待核对"
        case .confirmed: storage = "最近一条已存本机，云端已确认"
        }
        let status: String
        switch cloud.phase {
        case .disconnected: status = "已断开连接"
        case .paused: status = "同步已暂停"
        case .authorization: status = "需要重新授权"
        case .offline: status = "当前离线"
        case .rateLimited: status = "GitHub 限流"
        case .conflict: status = "资料库存在冲突"
        case .checking, .downloading, .uploading, .applying, .publishing: status = "资料库同步中"
        case .blocked: status = cloud.problem == nil ? "同步需要处理" : "同步失败"
        case .pending: status = state == .queued ? "" : "资料库有待传内容"
        case .local, .synced: status = ""
        }
        var details = [storage]
        if !status.isEmpty { details.append(status) }
        if !binding.repository.canWrite { details.append("仓库只读") }
        return details.joined(separator: " · ")
    }
}

extension Session {
    func recordReview(_ event: VaultReviewEvent, finished: @escaping @MainActor (String?) -> Void) {
        guard let library, operation == nil, !closing else { return }
        perform("正在保存复习记录") {
            do {
                let updated = try await library.recordReview(event)
                guard self.library === library, !self.closing else { return }
                self.personal = updated
                ReviewReminders.shared.refresh(self)
                self.announce()
                let records =
                    updated.reviews(for: event.subjectID)
                    + self.learning.english.blockPractice(event.subjectID)
                if let due = try? ReviewMemory.project(records)[event.subjectID]?.due {
                    self.notice =
                        "已在本机记录「\(event.result.feedback)」。建议下次复习 "
                        + due.formatted(
                            date: .abbreviated, time: .shortened)
                } else {
                    self.notice = "已在本机保存复习记录"
                }
                finished(nil)
            } catch {
                guard self.library === library, !self.closing else { return }
                finished(error.localizedDescription)
            }
        }
    }
}
