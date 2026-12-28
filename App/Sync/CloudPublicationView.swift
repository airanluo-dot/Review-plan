import StudyStore
import SwiftUI

extension PublicationReview {
    var summary: String {
        switch stage {
        case .preparing: "正在准备的修改尚未发布"
        case .submitted: "正在核对 GitHub 是否已接收"
        case .accepted: "GitHub 已接收，等待应用到本机"
        case .incoming: "云端版本待写入本机"
        }
    }

    var recoveryHint: String {
        switch stage {
        case .preparing:
            "继续同步会复核仓库版本。遇到权限、额度或仓库规则限制时，也可以先暂停，调整后重新准备。"
        case .submitted:
            "请求已发出，结果尚未确定。继续同步会先查提交历史。若分支历史被改写，请联系仓库管理员核对下方批次。"
        case .accepted:
            "请保留本机资料和队列。继续同步会核对已接收的提交，并将之后的本机修改一起保留。"
        case .incoming:
            "继续同步会核对并应用这个版本。暂停后也可以重新预览。"
        }
    }
}

struct CloudPublicationView: View {
    let model: CloudModel
    let review: PublicationReview
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(review.summary, systemImage: review.canReplan ? "doc.badge.clock" : "clock.arrow.circlepath")
                .font(.headline)
            Text(review.recoveryHint).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.secondary)
            LabeledContent("批次编号") {
                Text(review.id.uuidString.lowercased()).font(.caption.monospaced()).textSelection(.enabled)
            }
            LabeledContent("准备时的分支版本") { revision(review.previousHead) }
            if let id = review.commit {
                LabeledContent(review.stage == .incoming ? "下载版本" : "待核对的提交") { revision(id) }
            }
            Text("已纳入 \(review.capturedChanges) 条本机修改，已准备 \(review.preparedOriginals) 份大附件。")
                .foregroundStyle(.secondary)
            if review.canReplan {
                Button("暂停并保留修改…") { confirm = true }
                    .disabled(model.busy || !model.canUseAccount)
                    .accessibilityIdentifier("cloud.defer.plan")
                    .confirmationDialog("暂停并重新准备这批修改？", isPresented: $confirm, titleVisibility: .visible) {
                        Button("暂停并保留修改") {
                            model.run("暂停并保留修改") { service in
                                try service.deferUnsentPlan(review)
                                model.feedback = "已暂停。待传修改仍在本机，继续同步时会按新版本重新核对。"
                            }
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("将清除这一次的准备计划。待传记录、原件和整理选择都会保留。已经上传到 GitHub 的大附件仍可能计入用量。")
                    }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cloud.publication")
    }

    private func revision(_ value: String) -> some View {
        Text(value).font(.caption.monospaced()).textSelection(.enabled)
            .lineLimit(1).truncationMode(.middle).help(value)
    }
}
