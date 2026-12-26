import Foundation
import StudyCore
import StudyMath
import StudyStore

let args = Array(CommandLine.arguments.dropFirst())

func validate(_ directory: String, strict: Bool) throws {
    let files = try FileTree.read(URL(fileURLWithPath: directory, isDirectory: true))
    let catalog = try Catalog(files: files)
    guard !catalog.courses.isEmpty else { throw ContentError(directory, "目录没有受管课程") }
    guard !catalog.readOnly else { throw ContentError(directory, "含新版格式，请升级后再校验") }
    var warnings = catalog.timeWarnings.count
    for issue in catalog.timeWarnings { print(issue) }
    var blocks = 0
    for lesson in catalog.lessons {
        for module in lesson.modules {
            if module.header.isReadOnly {
                print("\(module.path) 只读，暂不支持这种模块")
                warnings += 1
            }
            for block in module.blocks {
                blocks += 1
                for issue in MathSyntax.diagnostics(in: block.text) {
                    print("\(module.path) 第 \(block.line + issue.line - 1) 行第 \(issue.column) 列 · \(issue.message)")
                    warnings += 1
                }
            }
        }
    }
    if strict && warnings != 0 { throw ContentError(directory, "有 \(warnings) 项待核对") }
    print(
        "校验通过 · \(catalog.courses.count) 课程 · \(catalog.units.count) 单元 · \(catalog.lessons.count) 课次 · \(blocks) 内容块 · \(warnings) 提示"
    )
}

do {
    switch args.first {
    case "validate":
        let paths = args.dropFirst().filter { $0 != "--strict" }
        for path in paths.isEmpty ? ["content"] : Array(paths) {
            try validate(path, strict: args.contains("--strict"))
        }
    case "id":
        let count = args.count > 1 ? Int(args[1]) ?? 0 : 1
        guard (1...1000).contains(count) else { throw ContentError("", "请输入 1 到 1000 之间的数量") }
        for _ in 0..<count { print(UUID().uuidString.lowercased()) }
    default:
        print(
            """
            Review plan · 只读校验和 UUID 工具
            swift run review-plan validate [--strict] [content] [Examples/v2]
            swift run review-plan id [数量]
            """)
        if args.first != "--help" { exit(2) }
    }
} catch {
    FileHandle.standardError.write(Data(("校验未通过 · " + error.localizedDescription + "\n").utf8))
    exit(1)
}
