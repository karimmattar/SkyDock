import Foundation

// The Command Bar's text smarts: arithmetic, unit conversion and result ranking. Pure, so
// they are unit-tested; the app turns them into rows.

// MARK: - Calculator

/// Evaluates arithmetic typed into the Command Bar: `+ - * / % ^`, parentheses, `×` `÷`,
/// constants (`pi`, `e`) and a few functions (`sqrt`, `abs`, `round`, `floor`, `ceil`, `ln`,
/// `log`, `log2`, `sin`, `cos`, `tan`). A hand-written parser (no `NSExpression`), so odd input
/// can't raise an exception or run anything.
public enum Calculator {
    public static let maxLength = 200

    /// The value of `text`, or nil when it isn't arithmetic. A bare number is not a calculation.
    public static func evaluate(_ text: String) -> Double? {
        let source = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "=", with: "")
        guard !source.isEmpty, source.count <= maxLength,
              let tokens = tokenize(source), tokens.contains(where: \.isOperation) else { return nil }
        var parser = Parser(tokens: tokens)
        guard let value = parser.parseExpression(depth: 0), parser.atEnd, value.isFinite else { return nil }
        return value
    }

    /// `42`, `3.1415926536`, `1.5e+21`: up to 10 significant digits, no trailing zeros.
    public static func format(_ value: Double) -> String {
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        if abs(value) >= 1e15 || abs(value) < 1e-6 {
            return String(format: "%.6g", value)
        }
        var text = String(format: "%.10g", value)
        if text.contains("."), !text.contains("e") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }

    enum Token: Equatable {
        case number(Double)
        case op(Character)
        case open, close
        case name(String)

        var isOperation: Bool {
            switch self {
            case .op, .name: return true
            default: return false
            }
        }

        var isName: Bool {
            if case .name = self { return true }
            return false
        }
    }

    static func tokenize(_ text: String) -> [Token]? {
        var tokens: [Token] = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }
            if c.isNumber || c == "." {
                var j = i
                while j < chars.count, chars[j].isNumber || chars[j] == "." || chars[j] == "_" { j += 1 }
                // Exponent: 1e6, 2.5E-3
                if j < chars.count, chars[j] == "e" || chars[j] == "E",
                   j + 1 < chars.count, chars[j + 1].isNumber || ((chars[j + 1] == "-" || chars[j + 1] == "+") && j + 2 < chars.count && chars[j + 2].isNumber) {
                    j += 2
                    while j < chars.count, chars[j].isNumber { j += 1 }
                }
                let literal = String(chars[i..<j]).replacingOccurrences(of: "_", with: "")
                guard let value = Double(literal) else { return nil }
                tokens.append(.number(value))
                i = j
                continue
            }
            if c.isLetter {
                var j = i
                while j < chars.count, chars[j].isLetter || chars[j].isNumber { j += 1 }
                let name = String(chars[i..<j]).lowercased()
                guard Parser.functions[name] != nil || Parser.constants[name] != nil else { return nil }
                tokens.append(.name(name))
                i = j
                continue
            }
            switch c {
            case "+", "-", "*", "/", "%", "^": tokens.append(.op(c))
            case "×": tokens.append(.op("*"))
            case "÷": tokens.append(.op("/"))
            case "−": tokens.append(.op("-"))
            case "(": tokens.append(.open)
            case ")": tokens.append(.close)
            default: return nil
            }
            i += 1
        }
        return tokens
    }

    struct Parser {
        let tokens: [Token]
        var index = 0
        static let maxDepth = 64

        static let functions: [String: (Double) -> Double] = [
            "sqrt": { $0.squareRoot() }, "abs": { Swift.abs($0) }, "round": { $0.rounded() },
            "floor": { $0.rounded(.down) }, "ceil": { $0.rounded(.up) }, "ln": { Foundation.log($0) },
            "log": { Foundation.log10($0) }, "log2": { Foundation.log2($0) }, "sin": { Foundation.sin($0) },
            "cos": { Foundation.cos($0) }, "tan": { Foundation.tan($0) },
        ]
        static let constants: [String: Double] = ["pi": Double.pi, "π": Double.pi, "e": Foundation.exp(1.0)]

        var atEnd: Bool { index >= tokens.count }

        init(tokens: [Token]) { self.tokens = tokens }

        mutating func peek() -> Token? { index < tokens.count ? tokens[index] : nil }

        // expression := term (('+' | '-') term)*
        mutating func parseExpression(depth: Int) -> Double? {
            guard depth < Self.maxDepth, var value = parseTerm(depth: depth) else { return nil }
            while case .op(let op)? = peek(), op == "+" || op == "-" {
                index += 1
                guard let rhs = parseTerm(depth: depth) else { return nil }
                value = op == "+" ? value + rhs : value - rhs
            }
            return value
        }

        // term := unary (('*' | '/' | '%') unary | implicit-multiplication)*
        mutating func parseTerm(depth: Int) -> Double? {
            guard var value = parseUnary(depth: depth) else { return nil }
            while true {
                if case .op(let op)? = peek(), op == "*" || op == "/" || op == "%" {
                    index += 1
                    guard let rhs = parseUnary(depth: depth) else { return nil }
                    switch op {
                    case "*": value *= rhs
                    case "/": guard rhs != 0 else { return nil }; value /= rhs
                    default: guard rhs != 0 else { return nil }; value = value.truncatingRemainder(dividingBy: rhs)
                    }
                } else if let next = peek(), next == .open || next.isName {
                    // 2(3+4), 2pi, 3sqrt(4)
                    guard let rhs = parsePower(depth: depth) else { return nil }
                    value *= rhs
                } else {
                    return value
                }
            }
        }

        // unary := ('-' | '+') unary | power      (so -2^2 is -(2^2), as in maths)
        mutating func parseUnary(depth: Int) -> Double? {
            guard depth < Self.maxDepth else { return nil }
            if case .op(let op)? = peek(), op == "-" || op == "+" {
                index += 1
                guard let value = parseUnary(depth: depth + 1) else { return nil }
                return op == "-" ? -value : value
            }
            return parsePower(depth: depth)
        }

        // power := primary ('^' unary)?           (right-associative: 2^3^2 is 2^9)
        mutating func parsePower(depth: Int) -> Double? {
            guard let base = parsePrimary(depth: depth) else { return nil }
            if case .op("^")? = peek() {
                index += 1
                guard let exponent = parseUnary(depth: depth + 1) else { return nil }
                return Foundation.pow(base, exponent)
            }
            return base
        }

        // primary := number | constant | function '(' expression ')' | '(' expression ')'
        mutating func parsePrimary(depth: Int) -> Double? {
            guard let token = peek() else { return nil }
            index += 1
            switch token {
            case .number(let value):
                return value
            case .open:
                guard let value = parseExpression(depth: depth + 1), case .close? = peek() else { return nil }
                index += 1
                return value
            case .name(let name):
                if let constant = Self.constants[name] { return constant }
                guard let function = Self.functions[name], case .open? = peek() else { return nil }
                index += 1
                guard let argument = parseExpression(depth: depth + 1), case .close? = peek() else { return nil }
                index += 1
                return function(argument)
            default:
                return nil
            }
        }
    }
}

// MARK: - Unit conversion

/// "10 km to mi", "72f in c", "1.5 GB to MB", "90 min to h": offline conversion between common
/// units of length, mass, temperature, volume, time, data and speed.
public enum UnitConversion {
    public struct Result: Equatable {
        public var value: Double
        public var unit: String
        /// "6.214 mi"
        public var text: String { Calculator.format((value * 10_000).rounded() / 10_000) + " " + unit }
    }

    struct UnitDef {
        let symbol: String
        let dimension: String
        /// Multiply by this to get the base unit (and add `offset` first, for temperature).
        let factor: Double
        var offset: Double = 0
    }

    static let units: [String: UnitDef] = {
        var table: [String: UnitDef] = [:]
        func add(_ names: [String], _ symbol: String, _ dimension: String, _ factor: Double, offset: Double = 0) {
            for name in names { table[name] = UnitDef(symbol: symbol, dimension: dimension, factor: factor, offset: offset) }
        }
        // Length (metres)
        add(["mm", "millimeter", "millimeters", "millimetre", "millimetres"], "mm", "length", 0.001)
        add(["cm", "centimeter", "centimeters", "centimetre", "centimetres"], "cm", "length", 0.01)
        add(["m", "meter", "meters", "metre", "metres"], "m", "length", 1)
        add(["km", "kilometer", "kilometers", "kilometre", "kilometres"], "km", "length", 1000)
        add(["in", "inch", "inches", "\""], "in", "length", 0.0254)
        add(["ft", "foot", "feet", "'"], "ft", "length", 0.3048)
        add(["yd", "yard", "yards"], "yd", "length", 0.9144)
        add(["mi", "mile", "miles"], "mi", "length", 1609.344)
        add(["nmi", "nauticalmile", "nauticalmiles"], "nmi", "length", 1852)
        // Mass (kilograms)
        add(["mg", "milligram", "milligrams"], "mg", "mass", 1e-6)
        add(["g", "gram", "grams"], "g", "mass", 0.001)
        add(["kg", "kilogram", "kilograms", "kilo", "kilos"], "kg", "mass", 1)
        add(["t", "tonne", "tonnes"], "t", "mass", 1000)
        add(["oz", "ounce", "ounces"], "oz", "mass", 0.028349523125)
        add(["lb", "lbs", "pound", "pounds"], "lb", "mass", 0.45359237)
        add(["st", "stone", "stones"], "st", "mass", 6.35029318)
        // Temperature (kelvin): kelvin = (value + offset) * factor
        add(["c", "°c", "celsius", "degc"], "°C", "temperature", 1, offset: 273.15)
        add(["f", "°f", "fahrenheit", "degf"], "°F", "temperature", 5.0 / 9.0, offset: 459.67)
        add(["k", "kelvin"], "K", "temperature", 1)
        // Volume (litres)
        add(["ml", "milliliter", "milliliters", "millilitre", "millilitres"], "ml", "volume", 0.001)
        add(["cl", "centiliter", "centilitre"], "cl", "volume", 0.01)
        add(["dl", "deciliter", "decilitre"], "dl", "volume", 0.1)
        add(["l", "liter", "liters", "litre", "litres"], "l", "volume", 1)
        add(["tsp", "teaspoon", "teaspoons"], "tsp", "volume", 0.00492892159375)
        add(["tbsp", "tablespoon", "tablespoons"], "tbsp", "volume", 0.01478676478125)
        add(["floz", "fl oz", "fluidounce", "fluidounces"], "fl oz", "volume", 0.0295735295625)
        add(["cup", "cups"], "cup", "volume", 0.2365882365)
        add(["pt", "pint", "pints"], "pt", "volume", 0.473176473)
        add(["qt", "quart", "quarts"], "qt", "volume", 0.946352946)
        add(["gal", "gallon", "gallons"], "gal", "volume", 3.785411784)
        // Time (seconds)
        add(["ms", "millisecond", "milliseconds"], "ms", "time", 0.001)
        add(["s", "sec", "secs", "second", "seconds"], "s", "time", 1)
        add(["min", "mins", "minute", "minutes"], "min", "time", 60)
        add(["h", "hr", "hrs", "hour", "hours"], "h", "time", 3600)
        add(["d", "day", "days"], "d", "time", 86_400)
        add(["wk", "week", "weeks"], "wk", "time", 604_800)
        // Data (bytes; KB/MB/GB are decimal like Finder, KiB/MiB/GiB binary)
        add(["bit", "bits"], "bit", "data", 0.125)
        add(["b", "byte", "bytes"], "B", "data", 1)
        add(["kb", "kilobyte", "kilobytes"], "KB", "data", 1e3)
        add(["mb", "megabyte", "megabytes"], "MB", "data", 1e6)
        add(["gb", "gigabyte", "gigabytes"], "GB", "data", 1e9)
        add(["tb", "terabyte", "terabytes"], "TB", "data", 1e12)
        add(["kib"], "KiB", "data", 1024)
        add(["mib"], "MiB", "data", 1_048_576)
        add(["gib"], "GiB", "data", 1_073_741_824)
        add(["tib"], "TiB", "data", 1_099_511_627_776)
        // Speed (metres per second)
        add(["m/s", "mps"], "m/s", "speed", 1)
        add(["km/h", "kmh", "kph"], "km/h", "speed", 1000.0 / 3600.0)
        add(["mph"], "mph", "speed", 0.44704)
        add(["kn", "kt", "knot", "knots"], "kn", "speed", 1852.0 / 3600.0)
        return table
    }()

    /// Converts "<number> <unit> to|in|as|-> <unit>"; nil when the text isn't a conversion.
    public static func convert(_ text: String) -> Result? {
        let lower = text.lowercased().trimmingCharacters(in: .whitespaces)
        guard lower.count <= 80 else { return nil }
        var separatorRange: Range<String.Index>?
        for separator in [" to ", " in ", " as ", " -> ", " → ", "->", "→"] {
            if let range = lower.range(of: separator, options: .backwards) { separatorRange = range; break }
        }
        guard let separatorRange else { return nil }
        let left = lower[..<separatorRange.lowerBound].trimmingCharacters(in: .whitespaces)
        let target = lower[separatorRange.upperBound...].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "")

        // Split "72.5f" / "72.5 f" / "-40 °c" into number and unit.
        let chars = Array(left)
        var split = 0
        while split < chars.count, chars[split].isNumber || chars[split] == "." || chars[split] == "-" || chars[split] == "+"
            || chars[split] == "," || chars[split] == "_" { split += 1 }
        let numberText = String(chars[..<split]).replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "_", with: "")
        let sourceUnit = String(chars[split...]).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "")
        guard !numberText.isEmpty, let value = Double(numberText), value.isFinite,
              let from = units[sourceUnit], let to = units[target], from.dimension == to.dimension else { return nil }
        let base = (value + from.offset) * from.factor
        let converted = base / to.factor - to.offset
        guard converted.isFinite else { return nil }
        return Result(value: converted, unit: to.symbol)
    }
}

// MARK: - Ranking

public enum CommandBarRanking {
    /// How well `query` matches an item, or nil for no match. Prefix and word-start matches of
    /// the title beat scattered matches; keywords count a little less than the title. Scattered
    /// (fuzzy) matches need three characters, or two letters would match nearly everything.
    public static func score(query: String, title: String, keywords: [String] = []) -> Int? {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return 0 }
        let t = title.lowercased()
        var best: Int?
        if t == q { best = 10_000 }
        else if t.hasPrefix(q) { best = 5_000 - t.count }
        else if t.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "." }).contains(where: { $0.hasPrefix(q) }) {
            best = 3_000 - t.count
        } else if q.count >= 3, let fuzzy = FuzzyMatcher.score(q, in: t) {
            best = 1_000 + fuzzy
        }
        for keyword in keywords {
            let k = keyword.lowercased()
            if k == q || k.hasPrefix(q) { best = max(best ?? 0, 2_500 - k.count) }
        }
        return best
    }
}
