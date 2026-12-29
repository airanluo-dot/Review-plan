import Foundation
import StudyCore

/// Generate the exercise and derivation from the same small integer parameters.
/// Each family has a provable answer count on its stated real domain.
public enum MathPractice {
    public static func generate(
        _ family: MathFamily, topic: String? = nil, sourceBlockID: UUID? = nil
    ) -> MathProblem {
        var generator = SystemRandomNumberGenerator()
        return generate(family, topic: topic, sourceBlockID: sourceBlockID, using: &generator)
    }

    public static func generate<R: RandomNumberGenerator>(
        _ family: MathFamily, topic: String? = nil, sourceBlockID: UUID? = nil, using rng: inout R
    ) -> MathProblem {
        func signed(_ n: Int) -> String { n < 0 ? "\(n)" : "+\(n)" }
        func exercise(_ text: String, _ result: String, _ steps: [String]) -> MathProblem {
            var problem = MathProblem(
                prompt: text, answer: result,
                explanation: steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"),
                topic: topic ?? family.rawValue, sourceBlockID: sourceBlockID)
            problem.family = family
            return problem
        }
        let a = Int.random(in: 2...9, using: &rng)
        let b = Int.random(in: -12...12, using: &rng)
        let k = Int.random(in: -8...8, using: &rng)
        switch family {
        case .linear:
            let c = a * k + b
            return exercise(
                "解一次方程 $\(a)x\(signed(b))=\(c)$。", "\(k)",
                [
                    "等式两边同时减去 $\(b)$，得 $\(a)x=\(c - b)$。",
                    "两边同除以 $\(a)$，得 $x=\(k)$。",
                    "代回原式，$\(a)\\times(\(k))\(signed(b))=\(c)$，等式成立。",
                ])
        case .quadratic:
            let m = k + Int.random(in: 1...12, using: &rng)
            let linear = -k - m
            let equation = "x^2\(linear == 0 ? "" : signed(linear) + "x")\(signed(k * m))"
            return exercise(
                "求 $\(equation)=0$ 的全部实根，用逗号分隔。", "\(k),\(m)",
                [
                    "先找两个数，和为 $\(-linear)$、积为 $\(k * m)$。取 $\(k)$ 和 $\(m)$。",
                    "原式可分解为 $(x\(signed(-k)))(x\(signed(-m)))=0$。",
                    "乘积为零时至少一个因式为零，得 $x=\(k)$ 或 $x=\(m)$。",
                ])
        case .polynomial:
            let y = a * k * k + b * k + a
            return exercise(
                "多项式 $P(x)=\(a)x^2\(signed(b))x+\(a)$ 除以 $x\(signed(-k))$，余数是多少？", "\(y)",
                [
                    "写作 $P(x)=(x\(signed(-k)))Q(x)+r$，余数 $r$ 是常数。",
                    "令 $x=\(k)$，第一项为零，故 $r=P(\(k))$。",
                    "代入得 $\(a)\\times(\(k))^2\(signed(b))\\times(\(k))+\(a)=\(y)$。",
                ])
        case .rational:
            let p = b + a
            return exercise(
                "函数 $f(x)=\\frac{x\(signed(-b))}{x\(signed(-p))}$ 的竖直渐近线的横坐标是多少？", "\(p)",
                [
                    "令分母为零，解得 $x=\(p)$，该点不在定义域。",
                    "代入分子得 $\(a)\\ne 0$，所以此处不能约分。",
                    "当 $x$ 趋向 $\(p)$ 时，函数绝对值趋于无穷，竖直渐近线是 $x=\(p)$。",
                ])
        case .radical:
            let solution = a * a - b
            return exercise(
                "在实数范围解 $\\sqrt{x\(signed(b))}=\(a)$。", "\(solution)",
                [
                    "根式有意义要求 $x\\geq\(-b)$，等式右边非负。",
                    "两边平方，得 $x\(signed(b))=\(a*a)$，解得 $x=\(solution)$。",
                    "代回 $\\sqrt{\(a*a)}=\(a)$，所得解满足定义域与原式。",
                ])
        case .exponential:
            let exponent = Int.random(in: 1...5, using: &rng)
            let value = (0..<exponent).reduce(1) { answer, _ in answer * a }
            return exercise(
                "解指数方程 $\(a)^{x\(signed(b))}=\(value)$。", "\(exponent-b)",
                [
                    "将等式右边写成同底幂，$\(value)=\(a)^{\(exponent)}$。",
                    "底数 $\(a)>1$，指数函数严格递增。两边相等则 $x\(signed(b))=\(exponent)$。",
                    "移项得 $x=\(exponent-b)$。",
                ])
        case .logarithm:
            let exponent = Int.random(in: 1...5, using: &rng)
            let value = (0..<exponent).reduce(1) { answer, _ in answer * a }
            return exercise(
                "求 $\\log_{\(a)}(\(value))\(signed(b))$ 的值。", "\(exponent+b)",
                [
                    "底数 $\(a)>1$ 且真数 $\(value)>0$，对数有定义。",
                    "因 $\(a)^{\(exponent)}=\(value)$，根据对数的定义，$\\log_{\(a)}(\(value))=\(exponent)$。",
                    "所以原式为 $\(exponent)\(signed(b))=\(exponent+b)$。",
                ])
        case .trigonometric:
            let n = 4 * b + Int.random(in: 0...3, using: &rng)
            let quarter = (n % 4 + 4) % 4
            let sine = [0, 1, 0, -1][quarter]
            let turn = "\\frac{\(n)\\pi}{2}"
            return exercise(
                "以弧度为单位，求 $\(a)\\sin(\(turn))\(signed(k))$ 的值。", "\(a * sine + k)",
                [
                    "正弦的周期为 $2\\pi$。把 $\(turn)$ 减去 $2\\pi\\times(\(b))$，得 $\\frac{\(quarter)\\pi}{2}$。",
                    "在单位圆上读取纵坐标，正弦值为 $\(sine)$。",
                    "代入得 $\(a)\\times(\(sine))\(signed(k))=\(a * sine + k)$。",
                ])
        case .piecewise:
            let cases = "\\begin{cases}\(a)x\(signed(b))&x<\(b)\\\\x^2\(signed(-b))&x\\geq \(b)\\end{cases}"
            let left = k < b
            let result = left ? a * k + b : k * k - b
            let calculation = left ? "\(a)\\times(\(k))\(signed(b))" : "(\(k))^2\(signed(-b))"
            return exercise(
                "设 $f(x)=\(cases)$，求 $f(\(k))$。", "\(result)",
                [
                    "$\(k)\(left ? "<" : "\\geq ")\(b)$，选择第\(left ? "一" : "二")个分支。",
                    "将 $x=\(k)$ 代入该分支，得到 $\(calculation)=\(result)$。",
                ])
        case .determinant:
            let d = Int.random(in: 1...9, using: &rng)
            let matrix = "\\begin{vmatrix}\(a)&\(b)\\\\\(k)&\(d)\\end{vmatrix}"
            return exercise(
                "计算二阶行列式 $\(matrix)$。", "\(a*d - b*k)",
                [
                    "主对角线两项乘积为 $\(a)\\times \(d)=\(a*d)$。",
                    "副对角线两项乘积为 $(\(b))\\times(\(k))=\(b*k)$。",
                    "前者减去后者，得 $\(a*d)-(\(b*k))=\(a*d - b*k)$。",
                ])
        case .vertex:
            let linear = -2 * a * b
            let c = a * b * b + k
            return exercise(
                "函数 $y=\(a)x^2\(signed(linear))x\(signed(c))$ 的最小值是多少？", "\(k)",
                [
                    "配方得 $y=\(a)(x\(signed(-b)))^2\(signed(k))$。",
                    "因为 $\(a)>0$ 且平方项非负，所以 $y\\geq \(k)$。",
                    "当 $x=\(b)$ 时平方项为零，最小值为 $\(k)$。",
                ])
        }
    }

    /// Never silently duplicate a question when a bank is too small.
    public static func paper(
        count: Int, bank: [MathProblem], families: [MathFamily], sourceBlockID: UUID? = nil
    ) throws -> [MathProblem] {
        guard (1...100).contains(count) else { throw ContentError("组卷", "每份试卷应有 1 到 100 题。") }
        var prompts = Set<String>()
        var identities = Set<UUID>()
        var selected = [MathProblem]()
        for item in bank.shuffled() where !identities.contains(item.id) && prompts.insert(item.prompt).inserted {
            identities.insert(item.id)
            selected.append(item)
            if selected.count == count { break }
        }
        var attempts = 0
        while selected.count < count, let family = families.randomElement(), attempts < count * 64 {
            attempts += 1
            let item = generate(family, sourceBlockID: sourceBlockID)
            if prompts.insert(item.prompt).inserted { selected.append(item) }
        }
        guard selected.count == count else {
            throw ContentError("组卷", "当前范围只选到了 \(selected.count) 道不同的题。请减少题量或加入自动生成题。")
        }
        return selected.shuffled()
    }
}
