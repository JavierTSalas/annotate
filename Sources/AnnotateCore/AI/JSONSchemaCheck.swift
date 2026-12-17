import Foundation

/// Checks a JSON value against a JSON Schema, for the answers of language models.
///
/// It knows the part of JSON Schema that the jobs of Annotate use: `type`
/// (one name or a list, with `null`), `properties`, `required`,
/// `additionalProperties`, `items`, `enum`, `minItems`, `maxItems`,
/// `minLength`, `maxLength`, `minimum` and `maximum`. A keyword that it does
/// not know is a problem of the schema, not a pass.
public enum JSONSchemaCheck {
    static let known: Set<String> = [
        "type", "properties", "required", "additionalProperties", "items", "enum", "minItems", "maxItems", "minLength",
        "maxLength", "minimum", "maximum", "description", "title",
    ]

    /// The errors of a value, each with its place: `$.terms[2].kind: must be one of person, product`.
    public static func validate(_ value: JSONValue, against schema: JSONValue, path: String = "$") -> [String] {
        var errors: [String] = []
        check(value, schema, path, &errors)
        return errors
    }

    private static func name(_ v: JSONValue) -> String {
        switch v {
        case .null: return "null"
        case .bool: return "boolean"
        case .number(let n): return n.rounded() == n ? "integer" : "number"
        case .string: return "string"
        case .array: return "array"
        case .object: return "object"
        }
    }

    private static func types(_ schema: JSONValue) -> [String]? {
        if let one = schema["type"]?.stringValue { return [one] }
        if case .array(let many)? = schema["type"] { return many.compactMap(\.stringValue) }
        return nil
    }

    private static func check(_ v: JSONValue, _ schema: JSONValue, _ path: String, _ errors: inout [String]) {
        guard errors.count < 50 else { return }
        if let allowed = types(schema) {
            let actual = name(v)
            let ok = allowed.contains(actual) || (actual == "integer" && allowed.contains("number"))
            guard ok else {
                errors.append("\(path): must be \(allowed.joined(separator: " or ")), not \(actual)")
                return
            }
        }
        if case .array(let options)? = schema["enum"], !options.contains(v) {
            errors.append("\(path): must be one of \(options.map { $0.stringValue ?? $0.text() }.joined(separator: ", "))")
        }
        switch v {
        case .string(let s):
            if let min = schema["minLength"]?.intValue, s.count < min { errors.append("\(path): must have at least \(min) characters") }
            if let max = schema["maxLength"]?.intValue, s.count > max { errors.append("\(path): must have at most \(max) characters") }
        case .number(let n):
            if case .number(let min)? = schema["minimum"], n < min { errors.append("\(path): must be at least \(JSONValue.number(min).text())") }
            if case .number(let max)? = schema["maximum"], n > max { errors.append("\(path): must be at most \(JSONValue.number(max).text())") }
        case .array(let items):
            if let min = schema["minItems"]?.intValue, items.count < min { errors.append("\(path): must have at least \(min) items") }
            if let max = schema["maxItems"]?.intValue, items.count > max { errors.append("\(path): must have at most \(max) items") }
            if let each = schema["items"] {
                for (i, item) in items.enumerated() { check(item, each, "\(path)[\(i)]", &errors) }
            }
        case .object(let fields):
            var properties: [String: JSONValue] = [:]
            if case .object(let p)? = schema["properties"] { properties = p }
            if case .array(let required)? = schema["required"] {
                for key in required.compactMap(\.stringValue) where fields[key] == nil { errors.append("\(path).\(key): is missing") }
            }
            for key in fields.keys.sorted() {
                if let sub = properties[key] {
                    check(fields[key]!, sub, "\(path).\(key)", &errors)
                } else if schema["additionalProperties"]?.boolValue == false {
                    errors.append("\(path).\(key): is not a field of this object")
                } else if let extra = schema["additionalProperties"], extra.boolValue == nil {
                    check(fields[key]!, extra, "\(path).\(key)", &errors)
                }
            }
        case .null, .bool:
            break
        }
    }

    /// Why a schema is not strict. Empty: every object closes its fields
    /// (`additionalProperties: false`), every field is required (an optional
    /// value has a type list with `null`), and each keyword is one that
    /// `validate` checks. A strict schema is what the strict mode of a provider accepts.
    public static func strictProblems(_ schema: JSONValue, path: String = "$") -> [String] {
        var problems: [String] = []
        guard case .object(let fields) = schema else { return ["\(path): a schema must be an object"] }
        for key in fields.keys.sorted() where !known.contains(key) { problems.append("\(path): the keyword \(key) is not checked") }
        guard let kinds = types(schema) else { return problems + ["\(path): has no type"] }
        if kinds.contains("object") {
            var properties: [String: JSONValue] = [:]
            if case .object(let p)? = schema["properties"] { properties = p }
            if schema["additionalProperties"]?.boolValue != false { problems.append("\(path): needs additionalProperties false") }
            var required: [String] = []
            if case .array(let r)? = schema["required"] { required = r.compactMap(\.stringValue) }
            for key in properties.keys.sorted() {
                if !required.contains(key) { problems.append("\(path).\(key): must be in required. Use a type list with null for an optional value") }
                problems += strictProblems(properties[key]!, path: "\(path).\(key)")
            }
            for key in required where properties[key] == nil { problems.append("\(path).\(key): is required and has no schema") }
        }
        if kinds.contains("array") {
            if let items = schema["items"] { problems += strictProblems(items, path: "\(path)[]") } else { problems.append("\(path): an array needs items") }
        }
        return problems
    }
}
