import SwiftUI
import UIKit

/// VS Code Dark+-inspired palette (approximate).
private enum VSCodeTheme {
    static let background = UIColor(red: 0.12, green: 0.11, blue: 0.10, alpha: 1)
    static let foreground = UIColor(red: 0.83, green: 0.83, blue: 0.83, alpha: 1)
    static let comment    = UIColor(red: 0.42, green: 0.60, blue: 0.33, alpha: 1)
    static let string     = UIColor(red: 0.81, green: 0.57, blue: 0.47, alpha: 1)
    static let number     = UIColor(red: 0.71, green: 0.81, blue: 0.66, alpha: 1)
    static let keyword    = UIColor(red: 0.34, green: 0.61, blue: 0.84, alpha: 1)
    static let control    = UIColor(red: 0.77, green: 0.53, blue: 0.75, alpha: 1)
    static let typeName   = UIColor(red: 0.31, green: 0.79, blue: 0.69, alpha: 1)
    static let function   = UIColor(red: 0.86, green: 0.86, blue: 0.67, alpha: 1)
    static let preprocess = UIColor(red: 0.77, green: 0.53, blue: 0.75, alpha: 1)
}

struct CodeEditorView: UIViewRepresentable {
    @Binding var text: String
    var fileExtension: String

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.delegate = context.coordinator
        textView.backgroundColor = VSCodeTheme.background
        textView.textColor = VSCodeTheme.foreground
        textView.font = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        textView.autocapitalizationType = .none
        textView.autocorrectionType = .no
        textView.spellCheckingType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.keyboardDismissMode = .interactive
        textView.alwaysBounceVertical = true
        textView.textContainerInset = UIEdgeInsets(top: 18, left: 14, bottom: 24, right: 14)
        textView.text = text
        context.coordinator.applyHighlighting(to: textView, force: true)
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.parent = self
        if textView.text != text {
            let oldSelection = textView.selectedRange
            textView.text = text
            let length = (text as NSString).length
            let location = min(oldSelection.location, length)
            textView.selectedRange = NSRange(location: location, length: 0)
            context.coordinator.applyHighlighting(to: textView, force: true)
        } else if context.coordinator.lastExtension != fileExtension {
            context.coordinator.applyHighlighting(to: textView, force: true)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CodeEditorView
        private var lastHighlightedText: String?
        var lastExtension: String = ""

        init(_ parent: CodeEditorView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            applyHighlighting(to: textView)
        }

        func applyHighlighting(to textView: UITextView, force: Bool = false) {
            let source = textView.text ?? ""
            let ext = parent.fileExtension.lowercased()
            guard force || source != lastHighlightedText || ext != lastExtension else { return }
            lastHighlightedText = source
            lastExtension = ext

            let storage = textView.textStorage
            let fullRange = NSRange(location: 0, length: (source as NSString).length)
            let selection = textView.selectedRange
            let contentOffset = textView.contentOffset
            let baseFont = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)

            storage.beginEditing()
            if fullRange.length > 0 {
                storage.setAttributes([
                    .font: baseFont,
                    .foregroundColor: VSCodeTheme.foreground
                ], range: fullRange)
            }

            var protected = [NSRange]()
            protected += colorMatches(in: source, fullRange: fullRange, storage: storage,
                                      pattern: commentPattern(for: ext), color: VSCodeTheme.comment)
            protected += colorMatches(in: source, fullRange: fullRange, storage: storage,
                                      pattern: stringPattern(for: ext), color: VSCodeTheme.string)

            let language = LanguageRules.rules(for: ext)
            applyOutsideProtected(source: source, fullRange: fullRange, storage: storage,
                                  protected: protected, pattern: language.preprocessor,
                                  color: VSCodeTheme.preprocess)
            applyOutsideProtected(source: source, fullRange: fullRange, storage: storage,
                                  protected: protected, pattern: language.keywords,
                                  color: VSCodeTheme.keyword)
            applyOutsideProtected(source: source, fullRange: fullRange, storage: storage,
                                  protected: protected, pattern: language.control,
                                  color: VSCodeTheme.control)
            applyOutsideProtected(source: source, fullRange: fullRange, storage: storage,
                                  protected: protected, pattern: language.types,
                                  color: VSCodeTheme.typeName)
            applyOutsideProtected(source: source, fullRange: fullRange, storage: storage,
                                  protected: protected, pattern: #"\b[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?\b"#,
                                  color: VSCodeTheme.number)
            applyOutsideProtected(source: source, fullRange: fullRange, storage: storage,
                                  protected: protected, pattern: language.functions,
                                  color: VSCodeTheme.function)

            storage.endEditing()

            textView.selectedRange = NSRange(
                location: min(selection.location, fullRange.length),
                length: min(selection.length, max(0, fullRange.length - min(selection.location, fullRange.length)))
            )
            textView.setContentOffset(contentOffset, animated: false)
        }

        @discardableResult
        private func colorMatches(in source: String, fullRange: NSRange, storage: NSTextStorage,
                                  pattern: String, color: UIColor) -> [NSRange] {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return [] }
            var ranges: [NSRange] = []
            for match in regex.matches(in: source, range: fullRange) where match.range.location != NSNotFound {
                storage.addAttribute(.foregroundColor, value: color, range: match.range)
                ranges.append(match.range)
            }
            return ranges
        }

        private func applyOutsideProtected(source: String, fullRange: NSRange, storage: NSTextStorage,
                                           protected: [NSRange], pattern: String, color: UIColor) {
            guard !pattern.isEmpty,
                  let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return }
            for match in regex.matches(in: source, range: fullRange) where match.range.location != NSNotFound {
                if protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) { continue }
                storage.addAttribute(.foregroundColor, value: color, range: match.range)
            }
        }

        private func commentPattern(for ext: String) -> String {
            switch ext {
            case "py":
                return #"#.*?$"#
            case "html", "htm", "xml":
                return #"<!--[\s\S]*?-->"#
            case "css":
                return #"/\*[\s\S]*?\*/"#
            case "sql":
                return #"--.*?$|/\*[\s\S]*?\*/"#
            default:
                return #"//.*?$|/\*[\s\S]*?\*/"#
            }
        }

        private func stringPattern(for ext: String) -> String {
            switch ext {
            case "py":
                return #"'([^'\\]|\\.)*'|\"([^\"\\]|\\.)*\"|'''[\s\S]*?'''|\"\"\"[\s\S]*?\"\"\""#
            case "html", "htm", "xml":
                return #"\"([^\"\\]|\\.)*\"|'([^'\\]|\\.)*'"#
            default:
                return #"\"([^\"\\]|\\.)*\"|'([^'\\]|\\.)*'"#
            }
        }
    }
}

private struct LanguageRules {
    let keywords: String
    let control: String
    let types: String
    let functions: String
    let preprocessor: String

    static func rules(for ext: String) -> LanguageRules {
        switch ext {
        case "c", "h":
            return LanguageRules(
                keywords: #"\b(auto|break|case|char|const|continue|default|do|double|else|enum|extern|float|for|goto|if|inline|int|long|register|restrict|return|short|signed|sizeof|static|struct|switch|typedef|union|unsigned|void|volatile|while|_Bool|_Complex|_Imaginary|true|false|NULL)\b"#,
                control: #"\b(if|else|for|while|do|switch|case|default|break|continue|goto|return)\b"#,
                types: #"\b(int|char|float|double|void|long|short|signed|unsigned|_Bool|size_t|ssize_t|uint8_t|uint16_t|uint32_t|uint64_t|int8_t|int16_t|int32_t|int64_t|FILE|bool)\b"#,
                functions: #"\b(printf|scanf|sprintf|snprintf|fprintf|fscanf|malloc|calloc|realloc|free|memcpy|memmove|memset|strlen|strcpy|strncpy|strcmp|strncmp|fopen|fclose|fread|fwrite|exit|abort|atoi|atof|main)\b"#,
                preprocessor: #"^[ \t]*#\s*(include|define|ifdef|ifndef|endif|else|elif|pragma|undef|if|error|warning)\b.*$"#
            )
        case "cpp", "cc", "cxx", "hpp", "hh", "hxx":
            return LanguageRules(
                keywords: #"\b(alignas|alignof|and|and_eq|asm|auto|bitand|bitor|bool|break|case|catch|char|char8_t|char16_t|char32_t|class|compl|concept|const|consteval|constexpr|constinit|const_cast|continue|co_await|co_return|co_yield|decltype|default|delete|do|double|dynamic_cast|else|enum|explicit|export|extern|false|float|for|friend|goto|if|inline|int|long|mutable|namespace|new|noexcept|not|not_eq|nullptr|operator|or|or_eq|private|protected|public|register|reinterpret_cast|requires|return|short|signed|sizeof|static|static_assert|static_cast|struct|switch|template|this|thread_local|throw|true|try|typedef|typeid|typename|union|unsigned|using|virtual|void|volatile|wchar_t|while|xor|xor_eq)\b"#,
                control: #"\b(if|else|for|while|do|switch|case|default|break|continue|goto|return|try|catch|throw)\b"#,
                types: #"\b(int|char|float|double|void|long|short|signed|unsigned|bool|size_t|string|vector|map|set|unordered_map|unordered_set|pair|tuple|optional|variant|array|deque|list|queue|stack|shared_ptr|unique_ptr|weak_ptr|auto|wstring|ifstream|ofstream|ostream|istream|stringstream)\b"#,
                functions: #"\b(main|printf|scanf|cout|cin|cerr|endl|swap|move|forward|make_shared|make_unique|begin|end|size|empty|push_back|pop_back|emplace_back|insert|erase|find|sort|count)\b"#,
                preprocessor: #"^[ \t]*#\s*(include|define|ifdef|ifndef|endif|else|elif|pragma|undef|if|error|warning)\b.*$"#
            )
        case "py":
            return LanguageRules(
                keywords: #"\b(False|None|True|and|as|assert|async|await|break|class|continue|def|del|elif|else|except|finally|for|from|global|if|import|in|is|lambda|nonlocal|not|or|pass|raise|return|try|while|with|yield)\b"#,
                control: #"\b(if|elif|else|for|while|break|continue|return|try|except|finally|raise|with|yield|async|await)\b"#,
                types: #"\b(int|float|str|bool|list|dict|set|tuple|bytes|bytearray|object|type|Exception|BaseException)\b"#,
                functions: #"\b(print|len|range|enumerate|zip|map|filter|sorted|reversed|open|input|int|float|str|list|dict|set|tuple|type|isinstance|issubclass|hasattr|getattr|setattr|super|min|max|sum|abs|round|any|all)\b"#,
                preprocessor: ""
            )
        case "java":
            return LanguageRules(
                keywords: #"\b(abstract|assert|boolean|break|byte|case|catch|char|class|const|continue|default|do|double|else|enum|extends|final|finally|float|for|goto|if|implements|import|instanceof|int|interface|long|native|new|package|private|protected|public|return|short|static|strictfp|super|switch|synchronized|this|throw|throws|transient|try|void|volatile|while|true|false|null)\b"#,
                control: #"\b(if|else|for|while|do|switch|case|default|break|continue|return|try|catch|finally|throw)\b"#,
                types: #"\b(int|char|float|double|void|long|short|byte|boolean|String|Object|Integer|Double|Float|Boolean|List|ArrayList|Map|HashMap|Set|HashSet|Optional)\b"#,
                functions: #"\b(main|println|print|printf|length|size|equals|hashCode|toString|valueOf|parseInt|parseDouble)\b"#,
                preprocessor: ""
            )
        case "js", "mjs", "ts", "jsx", "tsx":
            return LanguageRules(
                keywords: #"\b(async|await|break|case|catch|class|const|continue|debugger|default|delete|do|else|enum|export|extends|false|finally|for|function|if|import|in|instanceof|let|new|null|return|static|super|switch|this|throw|true|try|typeof|var|void|while|with|yield|of|from|as)\b"#,
                control: #"\b(if|else|for|while|do|switch|case|default|break|continue|return|try|catch|finally|throw|await|yield)\b"#,
                types: #"\b(string|number|boolean|object|symbol|undefined|any|void|never|Array|Promise|Map|Set|Object|Function)\b"#,
                functions: #"\b(console|log|error|warn|parseInt|parseFloat|isNaN|setTimeout|setInterval|clearTimeout|JSON|stringify|parse|Math|Array|Object|Promise)\b"#,
                preprocessor: ""
            )
        case "swift":
            return LanguageRules(
                keywords: #"\b(associatedtype|class|deinit|enum|extension|fileprivate|func|import|init|inout|internal|let|open|operator|private|protocol|public|rethrows|static|struct|subscript|typealias|var|break|case|continue|default|defer|do|else|fallthrough|for|guard|if|in|repeat|return|switch|where|while|as|Any|catch|false|is|nil|super|self|Self|throw|throws|true|try|associativity|convenience|dynamic|didSet|final|get|infix|indirect|lazy|left|mutating|none|nonmutating|optional|override|postfix|precedence|prefix|Protocol|required|right|set|Type|unowned|weak|willSet)\b"#,
                control: #"\b(if|else|for|while|repeat|switch|case|default|break|continue|return|guard|defer|do|catch|throw|try)\b"#,
                types: #"\b(Int|Int8|Int16|Int32|Int64|UInt|UInt8|UInt16|UInt32|UInt64|Float|Double|Bool|String|Character|Array|Dictionary|Set|Optional|Result|Error|Any|AnyObject)\b"#,
                functions: #"\b(print|debugPrint|abs|min|max|stride|type|sizeof|MemoryLayout)\b"#,
                preprocessor: #"^[ \t]*#\s*(if|elseif|else|endif|available|selector|keyPath|colorLiteral|imageLiteral|fileLiteral)\b.*$"#
            )
        case "sql":
            return LanguageRules(
                keywords: #"\b(SELECT|FROM|WHERE|INSERT|INTO|VALUES|UPDATE|SET|DELETE|CREATE|TABLE|DROP|ALTER|INDEX|JOIN|LEFT|RIGHT|INNER|OUTER|ON|AS|AND|OR|NOT|NULL|PRIMARY|KEY|FOREIGN|REFERENCES|ORDER|BY|GROUP|HAVING|LIMIT|OFFSET|DISTINCT|UNION|ALL|EXISTS|BETWEEN|LIKE|IN|IS|ASC|DESC|COUNT|SUM|AVG|MIN|MAX)\b"#,
                control: #"\b(CASE|WHEN|THEN|ELSE|END)\b"#,
                types: #"\b(INTEGER|INT|TEXT|REAL|BLOB|NUMERIC|VARCHAR|CHAR|BOOLEAN|DATE|DATETIME|FLOAT|DOUBLE)\b"#,
                functions: #"\b(COUNT|SUM|AVG|MIN|MAX|LENGTH|UPPER|LOWER|SUBSTR|TRIM|COALESCE|IFNULL|ABS|ROUND)\b"#,
                preprocessor: ""
            )
        case "html", "htm":
            return LanguageRules(
                keywords: #"\b(html|head|body|div|span|p|a|img|ul|ol|li|table|tr|td|th|form|input|button|script|style|link|meta|title|h1|h2|h3|h4|h5|h6|header|footer|nav|section|article|main|aside)\b"#,
                control: "",
                types: "",
                functions: "",
                preprocessor: ""
            )
        case "css":
            return LanguageRules(
                keywords: #"\b(color|background|margin|padding|border|width|height|display|flex|grid|position|top|left|right|bottom|font|size|weight|family|align|justify|overflow|opacity|transition|transform|animation|z-index|content)\b"#,
                control: #"@[a-zA-Z-]+\b"#,
                types: #"\b(px|em|rem|vh|vw|%|rgb|rgba|hsl|hsla|var)\b"#,
                functions: #"\b(url|calc|var|rgb|rgba|hsl|hsla|linear-gradient|rotate|scale|translate)\b"#,
                preprocessor: ""
            )
        default:
            return LanguageRules(
                keywords: #"\b(if|else|for|while|return|class|struct|func|def|var|let|const|import|from|public|private|static|void|int|float|double)\b"#,
                control: #"\b(if|else|for|while|return|break|continue)\b"#,
                types: #"\b(int|float|double|void|string|bool|list|dict)\b"#,
                functions: #"\b(print|main|printf)\b"#,
                preprocessor: #"^[ \t]*#.*$"#
            )
        }
    }
}
