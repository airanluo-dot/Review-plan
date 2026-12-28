import StudyAtlas
import SwiftUI

/// Files without a proven original time stay visible and searchable without
/// inventing an event at download time.
struct UndatedFiles: View {
    let model: AtlasSession
    let projection: AtlasProjection
    var willChoose: () -> Void = {}
    @State private var query = ""

    private var matches: [String] {
        if query.isEmpty { return projection.undated }
        return projection.undated.filter {
            projection.tree.nodes[$0]?.path.localizedStandardContains(query) == true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("时间待补 · \(projection.undated.count) 份资料").font(.title3.bold())
            Text("云端没有提供这些文件的原始时间。可以在世界树中直接打开，或补充个人时间后在时间线上查看。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("查找文件或课次", text: $query).textFieldStyle(.roundedBorder)
            List(matches, id: \.self) { id in
                if let item = projection.tree.nodes[id] {
                    HStack {
                        Image(systemName: item.symbol).foregroundStyle(.tint).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).lineLimit(1)
                            Text(item.path).font(.caption).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(.secondary)
                        }.help(item.path)
                        Spacer()
                        Button("补充时间…") {
                            willChoose()
                            model.editTime(id)
                        }.accessibilityLabel("为\(item.title)补充时间")
                    }
                }
            }.listStyle(.inset).accessibilityLabel("缺少原始时间的资料")
        }.padding(18)
    }
}
