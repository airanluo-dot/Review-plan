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
    @State private var retry: VaultReviewEvent?
    @State private var failure: String?

    var body: some View {
        let events = session.personal.reviews(for: block)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("这次复习怎么样？").font(.headline)
                Spacer()
                Button("关闭", systemImage: "xmark.circle.fill", action: close)
                    .buttonStyle(.plain).labelStyle(.iconOnly)
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("review.close")
            }
            if events.isEmpty {
                Text("选一次感受，记录就会保存。掌握状态由你单独标记。")
                    .foregroundStyle(.secondary)
            } else {
                if let due = try? VaultReviewEvent.schedules(events)[block] {
                    Label(
                        "建议下次复习  " + due.formatted(date: .abbreviated, time: .shortened),
                        systemImage: "calendar"
                    )
                    .accessibilityIdentifier("review.next")
                }
                Divider()
                Text("已复习 \(events.count) 次").font(.subheadline.bold())
                    .accessibilityIdentifier("review.count")
                ForEach(events.prefix(3)) { item in
                    HStack {
                        Text(item.result.feedback)
                        Spacer()
                        Text(item.date.formatted(date: .abbreviated, time: .shortened))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }.accessibilityElement(children: .combine)
                }
            }
            if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
            if let retry {
                Button("重试保存「\(retry.result.feedback)」") { record(retry) }
                    .buttonStyle(.bordered).disabled(session.busy != nil)
            } else {
                HStack {
                    ForEach(VaultReviewEvent.Result.allCases, id: \.self) { result in
                        Button(result.feedback) {
                            record(.init(subjectID: block, role: "block", date: Date(), result: result))
                        }
                        .accessibilityIdentifier("review.result." + result.rawValue)
                    }
                }
                .buttonStyle(.bordered).disabled(session.busy != nil)
            }
            let shared = session.cloud?.binding?.personal.progress == true
            Label(
                shared ? "记录随学习进度同步到私有仓库。" : "记录保存在本机，会包含在私人备份中。",
                systemImage: shared ? "lock.icloud" : "lock"
            )
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.body).foregroundStyle(.primary).padding(18).frame(width: 348)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("review.popover")
    }

    private func record(_ event: VaultReviewEvent) {
        failure = nil
        session.recordReview(event) { error in
            if let error {
                retry = event
                failure = error
            } else {
                close()
            }
        }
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
                self.announce()
                let records = updated.reviews(for: event.subjectID)
                if let due = try? VaultReviewEvent.schedules(records)[event.subjectID] {
                    self.notice =
                        "已记录「\(event.result.feedback)」。建议下次复习 "
                        + due.formatted(
                            date: .abbreviated, time: .shortened)
                } else {
                    self.notice = "已保存复习记录"
                }
                finished(nil)
            } catch {
                guard self.library === library, !self.closing else { return }
                finished(error.localizedDescription)
            }
        }
    }
}
