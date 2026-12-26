import Foundation

enum MathSymbols {
    static let named: [String: MathNode] = {
        var names: [String: MathNode] = [:]
        func add(_ kind: SymbolKind, _ entries: [String: String]) {
            for (name, symbol) in entries { names[name] = .symbol(symbol, kind) }
        }
        add(
            .variable,
            [
                "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ",
                "varepsilon": "ε", "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ",
                "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ",
                "omicron": "ο", "pi": "π", "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ", "sigma": "σ",
                "varsigma": "ς", "tau": "τ", "upsilon": "υ", "phi": "ϕ", "varphi": "φ",
                "chi": "χ", "psi": "ψ", "omega": "ω",
            ])
        add(
            .normal,
            [
                "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
                "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
                "infty": "∞", "partial": "∂", "nabla": "∇", "forall": "∀", "exists": "∃",
                "neg": "¬", "emptyset": "∅", "angle": "∠", "triangle": "△", "ell": "ℓ", "prime": "′",
                "dots": "…", "ldots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱",
                "{": "{", "}": "}", "%": "%", "$": "$", "#": "#", "_": "_", "&": "&",
                "langle": "⟨", "rangle": "⟩", "vert": "|", "lvert": "|", "rvert": "|",
                "|": "‖", "Vert": "‖", "lVert": "‖", "rVert": "‖",
            ])
        add(
            .binary,
            [
                "pm": "±", "mp": "∓", "times": "×", "cdot": "·", "div": "÷", "ast": "∗",
                "circ": "∘", "oplus": "⊕", "otimes": "⊗", "cup": "∪", "cap": "∩",
                "land": "∧", "lor": "∨", "wedge": "∧", "vee": "∨", "setminus": "∖",
            ])
        add(
            .relation,
            [
                "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥", "lt": "<", "gt": ">",
                "ne": "≠", "neq": "≠", "approx": "≈", "equiv": "≡", "sim": "∼", "simeq": "≃",
                "cong": "≅", "propto": "∝", "perp": "⊥", "parallel": "∥", "ll": "≪", "gg": "≫",
                "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇",
                "to": "→", "rightarrow": "→", "leftarrow": "←", "leftrightarrow": "↔",
                "Rightarrow": "⇒", "Leftarrow": "⇐", "Leftrightarrow": "⇔", "mapsto": "↦",
            ])
        add(.large, ["sum": "∑", "prod": "∏", "coprod": "∐", "lim": "lim"])
        add(.integral, ["int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮"])
        for name in [
            "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan",
            "sinh", "cosh", "tanh", "log", "ln", "exp", "min", "max", "det", "gcd",
        ] {
            names[name] = .symbol(name, .function)
        }
        for (name, em) in [
            ",": 1.0 / 6, ":": 2.0 / 9, ";": 5.0 / 18, " ": 1.0 / 3,
            "quad": 1.0, "qquad": 2.0,
        ] {
            names[name] = .space(em)
        }
        return names
    }()

    static let fences: [String: String] = [
        "(": "(", ")": ")", "[": "[", "]": "]", "{": "{", "}": "}", ".": "",
        "|": "|", "\\vert": "|", "\\lvert": "|", "\\rvert": "|", "\\|": "‖",
        "\\Vert": "‖", "\\lVert": "‖", "\\rVert": "‖", "\\{": "{", "\\}": "}",
        "\\langle": "⟨", "\\rangle": "⟩", "\\lfloor": "⌊", "\\rfloor": "⌋",
        "\\lceil": "⌈", "\\rceil": "⌉",
    ]

    static let matrixFences = [
        "matrix": ("", ""), "pmatrix": ("(", ")"), "bmatrix": ("[", "]"),
        "Bmatrix": ("{", "}"), "vmatrix": ("|", "|"), "Vmatrix": ("‖", "‖"),
    ]

    static let blackboard = ["R": "ℝ", "C": "ℂ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "H": "ℍ", "P": "ℙ"]
}
