import Foundation

/// Turns simple inline LaTeX into readable plain text for the translated PDF, where no math
/// typesetting is available: Greek letters and operators become Unicode, `^{..}`/`_{..}` become
/// superscript/subscript digits where possible, `\frac{a}{b}` becomes `a/b`. Anything unknown is
/// kept as written, so the reader still sees the formula.
public enum LaTeXPlainText {
    static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π",
        "rho": "ρ", "sigma": "σ", "tau": "τ", "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ",
        "Psi": "Ψ", "Omega": "Ω",
        "times": "×", "cdot": "·", "cdots": "⋯", "ldots": "…", "dots": "…", "vdots": "⋮", "ddots": "⋱", "pm": "±", "mp": "∓",
        "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠", "approx": "≈", "sim": "∼", "simeq": "≃", "equiv": "≡",
        "propto": "∝", "infty": "∞", "partial": "∂", "nabla": "∇", "sum": "Σ", "prod": "Π", "int": "∫", "sqrt": "√",
        "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "supseteq": "⊇", "cup": "∪", "cap": "∩",
        "setminus": "∖", "emptyset": "∅", "forall": "∀", "exists": "∃", "neg": "¬", "lnot": "¬", "land": "∧", "lor": "∨",
        "to": "→", "rightarrow": "→", "leftarrow": "←", "Rightarrow": "⇒", "Leftarrow": "⇐", "leftrightarrow": "↔",
        "Leftrightarrow": "⇔", "mapsto": "↦", "uparrow": "↑", "downarrow": "↓", "longrightarrow": "⟶",
        "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉", "|": "‖", "Vert": "‖", "vert": "|",
        "circ": "∘", "oplus": "⊕", "otimes": "⊗", "odot": "⊙", "star": "⋆", "ast": "∗", "dagger": "†", "ddagger": "‡",
        "top": "⊤", "bot": "⊥", "perp": "⊥", "parallel": "∥", "angle": "∠", "triangle": "△", "prime": "′", "hbar": "ℏ", "ell": "ℓ",
        "mathbb{R}": "ℝ", "mathbb{N}": "ℕ", "mathbb{Z}": "ℤ", "mathbb{Q}": "ℚ", "mathbb{C}": "ℂ", "mathbb{E}": "𝔼", "mathbb{P}": "ℙ",
        "mathcal{L}": "ℒ", "mathcal{O}": "𝒪", "mathcal{N}": "𝒩", "mathcal{D}": "𝒟", "mathcal{X}": "𝒳", "mathcal{Y}": "𝒴",
        "quad": " ", "qquad": "  ", ",": " ", ";": " ", ":": " ", "!": "", " ": " ",
        "log": "log", "ln": "ln", "exp": "exp", "sin": "sin", "cos": "cos", "tan": "tan", "max": "max", "min": "min",
        "arg": "arg", "argmax": "argmax", "argmin": "argmin", "softmax": "softmax", "lim": "lim", "sup": "sup", "inf": "inf",
        "det": "det", "dim": "dim", "deg": "deg", "ker": "ker", "Pr": "Pr", "mathrm{d}": "d", "nonumber": "", "displaystyle": "",
        "left": "", "right": "", "big": "", "Big": "", "bigg": "", "Bigg": "", "bigl": "", "bigr": "", "Bigl": "", "Bigr": "",
        "label": "", "operatorname": "", "text": "", "textrm": "", "textit": "", "textbf": "", "mathrm": "", "mathbf": "", "mathit": "",
        "boldsymbol": "", "bm": "", "mathsf": "", "mathtt": "", "mathcal": "", "mathbb": "", "mathfrak": "", 
        
    ]

    static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "−": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ", "T": "ᵀ", "t": "ᵗ", "k": "ᵏ", "l": "ˡ",
        "m": "ᵐ", "d": "ᵈ", "j": "ʲ", "x": "ˣ", "a": "ᵃ", "b": "ᵇ", "c": "ᶜ", "e": "ᵉ", "o": "ᵒ", "p": "ᵖ", "r": "ʳ", "s": "ˢ", "u": "ᵘ", "v": "ᵛ",
        "h": "ʰ", "g": "ᵍ", "f": "ᶠ", "w": "ʷ", "y": "ʸ", "z": "ᶻ", "L": "ᴸ", "N": "ᴺ", "K": "ᴷ", "M": "ᴹ", "D": "ᴰ", "H": "ᴴ", "W": "ᵂ", "*": "*", "′": "′",
    ]
    static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "−": "₋", "=": "₌", "(": "₍", ")": "₎", "a": "ₐ", "e": "ₑ", "o": "ₒ", "x": "ₓ", "h": "ₕ", "k": "ₖ", "l": "ₗ",
        "m": "ₘ", "n": "ₙ", "p": "ₚ", "s": "ₛ", "t": "ₜ", "i": "ᵢ", "j": "ⱼ", "r": "ᵣ", "u": "ᵤ", "v": "ᵥ",
    ]

    private static let command = try! NSRegularExpression(pattern: "\\\\([A-Za-z]+|[,;:! |])(\\{([^{}]*)\\})?")
    static let accents: [String: String] = [
        "hat": "\u{0302}", "widehat": "\u{0302}", "bar": "\u{0304}", "overline": "\u{0304}", "tilde": "\u{0303}", "widetilde": "\u{0303}",
        "vec": "\u{20D7}", "dot": "\u{0307}", "ddot": "\u{0308}", "underline": "\u{0332}",
    ]
    private static let frac = try! NSRegularExpression(pattern: "\\\\(?:frac|tfrac|dfrac)\\{([^{}]*)\\}\\{([^{}]*)\\}")
    private static let sqrt = try! NSRegularExpression(pattern: "\\\\sqrt(?:\\[[^\\]]*\\])?\\{([^{}]*)\\}")
    private static let script = try! NSRegularExpression(pattern: "([\\^_])(\\{([^{}]*)\\}|[^\\s{}\\\\^_])")

    public static func render(_ latex: String) -> String {
        var s = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: "\\\\", with: " ")
        // Roots, then fractions (inside out, a few levels), before the braces are stripped.
        s = replace(sqrt, in: s) { m, text in "√" + wrap(String(text[Range(m.range(at: 1), in: text)!])) }
        for _ in 0..<3 {
            let next = replace(frac, in: s) { m, text in
                let a = text[Range(m.range(at: 1), in: text)!], b = text[Range(m.range(at: 2), in: text)!]
                return "\(wrap(String(a)))/\(wrap(String(b)))"
            }
            if next == s { break }
            s = next
        }
        s = replace(command, in: s) { m, text in
            let name = String(text[Range(m.range(at: 1), in: text)!])
            guard m.range(at: 3).location != NSNotFound, let r = Range(m.range(at: 3), in: text) else {
                return symbols[name] ?? name
            }
            let inner = String(text[r])
            if let sym = symbols[name + "{" + inner + "}"] { return sym }
            if let accent = accents[name] { return inner.count == 1 ? inner + accent : "(" + inner + ")" + accent }
            if let sym = symbols[name], sym.isEmpty { return inner }               // wrappers: \mathbf{x}, \text{..}
            if let sym = symbols[name] { return sym + "{" + inner + "}" }          // \sqrt handled earlier; others keep the argument
            return name + "{" + inner + "}"
        }
        // Sub/superscripts: ^{...} / _{...} / ^x, one pass from the end so results are not re-scanned.
        s = replace(script, in: s) { m, text in
            let op = text[Range(m.range(at: 1), in: text)!]
            let inner: String = m.range(at: 3).location != NSNotFound
                ? String(text[Range(m.range(at: 3), in: text)!]) : String(text[Range(m.range(at: 2), in: text)!])
            let table = op == "^" ? superscripts : subscripts
            let cleaned = inner.replacingOccurrences(of: "\\", with: "")
            var converted = ""
            var ok = !cleaned.isEmpty
            for ch in cleaned {
                if let c = table[ch] { converted.append(c) } else if ch == " " { continue } else { ok = false; break }
            }
            return ok ? converted : (op == "^" ? "^(\(cleaned))" : "_(\(cleaned))")
        }
        s = s.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        s = s.replacingOccurrences(of: "~", with: " ")
        return TextNormalizer.collapseWhitespace(s)
    }

    private static func wrap(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.count <= 1 || !t.contains(where: { " +-−".contains($0) }) ? t : "(\(t))"
    }

    private static func replace(_ re: NSRegularExpression, in text: String, _ body: (NSTextCheckingResult, String) -> String) -> String {
        var out = text
        let matches = re.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for m in matches.reversed() {
            guard let r = Range(m.range, in: text) else { continue }
            out.replaceSubrange(r, with: body(m, text))
        }
        return out
    }

    /// Replaces ⟦m12⟧ placeholders in a translated sentence by their plain-text formula.
    /// Returns the text and the UTF-16 ranges of the inserted formulas.
    public static func substitute(_ text: String, inlineMath: [String: String]) -> (String, [NSRange]) {
        let re = try! NSRegularExpression(pattern: "⟦(m\\d+)⟧")
        var out = ""
        var ranges: [NSRange] = []
        var last = text.startIndex
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(m.range, in: text), let idr = Range(m.range(at: 1), in: text) else { continue }
            out += text[last..<whole.lowerBound]
            let id = String(text[idr])
            let formula = inlineMath[id].map(render) ?? ""
            let start = out.utf16.count
            out += formula
            ranges.append(NSRange(location: start, length: formula.utf16.count))
            last = whole.upperBound
        }
        out += text[last...]
        return (TextNormalizer.collapseWhitespace(out) == out ? out : out, ranges)
    }
}
