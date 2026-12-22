#!/usr/bin/env python3
"""Generates the Swift types of the Messages API from the OpenAPI spec in the Anthropic Python SDK.

Usage: python3 Scripts/generate_types.py path/to/anthropic-sdk-python/scripts/mock-spec.json.gz

Run `swift format` afterwards. Only the schemas that ROOTS refer to are generated.
"""

import gzip
import hashlib
import json
import re
import sys
import textwrap
from pathlib import Path

ROOTS = [
    "Message",
    "CreateMessageParams",
    "MessageStreamEvent",
    "CountMessageTokensParams",
    "CountMessageTokensResponse",
]
OUTPUT = Path(__file__).resolve().parent.parent / "Sources/Anthropic/Generated"

RENAMES = {
    "InputMessageUnion": "MessageParam",
    "InputContentBlock": "ContentBlockParam",
    "CreateMessageParams": "MessageCreateParams",
    "CountMessageTokensParams": "MessageCountTokensParams",
    "CountMessageTokensResponse": "MessageTokensCount",
    "MessageStreamEvent": "RawMessageStreamEvent",
    "RequestImageTransformations": "ImageTransformations",
    "RequestCitationsConfig": "CitationsConfigParam",
}

# Names for the unions and enums that the spec defines inside a field. A type used in several places needs one entry.
INLINE_NAMES = {
    "Base64ImageSource.media_type": "ImageMediaType",
    "CacheControlEphemeral.ttl": "CacheTTL",
    "CitationsDelta.citation": "TextCitation",
    "ContainerSkill.type": "SkillType",
    "ContentBlockDeltaEvent.delta": "ContentBlockDelta",
    "ContentBlockSource.content": "ContentBlockSourceContent",
    "ContentBlockSource.content[]": "ContentBlockSourceBlock",
    "CreateMessageParams.container": "ContainerReference",
    "CreateMessageParams.service_tier": "ServiceTierParam",
    "CreateMessageParams.system": "SystemPrompt",
    "CreateMessageParams.tools[]": "ToolUnion",
    "RequestBashCodeExecutionToolResultBlock.content": "BashCodeExecutionToolResultContentParam",
    "RequestBrowserStateBlock.state_changes[]": "BrowserStateChange",
    "RequestCodeExecutionToolResultBlock.content": "CodeExecutionToolResultContentParam",
    "RequestDocumentBlock.source": "DocumentSourceParam",
    "RequestImageBlock.source": "ImageSource",
    "RequestImageTransformations.oversized_image": "OversizedImageBehavior",
    "RequestTextBlock.citations[]": "TextCitationParam",
    "RequestTextEditorCodeExecutionToolResultBlock.content": "TextEditorCodeExecutionToolResultContentParam",
    "RequestTextEditorCodeExecutionViewResultBlock.file_type": "TextEditorFileType",
    "RequestToolResultBlock.content": "ToolResultContent",
    "RequestToolResultBlock.content[]": "ToolResultContentBlock",
    "RequestToolResultBlock.status": "ToolResultStatus",
    "RequestToolSearchToolResultBlock.content": "ToolSearchToolResultContentParam",
    "RequestWebFetchToolResultBlock.content": "WebFetchToolResultContentParam",
    "RequestWebSearchToolResultBlock.content": "WebSearchToolResultContentParam",
    "ResponseBashCodeExecutionToolResultBlock.content": "BashCodeExecutionToolResultContent",
    "ResponseCodeExecutionToolResultBlock.content": "CodeExecutionToolResultContent",
    "ResponseDocumentBlock.source": "DocumentSource",
    "ResponseServerToolUseBlock.name": "ServerToolName",
    "ResponseTextEditorCodeExecutionToolResultBlock.content": "TextEditorCodeExecutionToolResultContent",
    "ResponseToolSearchToolResultBlock.content": "ToolSearchToolResultContent",
    "ResponseWebFetchToolResultBlock.content": "WebFetchToolResultContent",
    "ResponseWebSearchToolResultBlock.content": "WebSearchToolResultContent",
    "ToolSearchToolBM25_20251119.type": "ToolSearchToolBM25Type",
    "ToolSearchToolRegex_20251119.type": "ToolSearchToolRegexType",
    "Usage.service_tier": "ServiceTier",
    "WebFetchUrlSources.client_tool_results": "WebFetchURLSource",
    "WebFetchUrlSources.user_input": "WebFetchUserInputSource",
    "WebSearchTool_20260318.response_inclusion": "ResponseInclusion",
}

# Cases that can't be named after their value. `none` would be read as `Optional.none`.
CASE_NAMES = {
    ("CacheTTL", "5m"): "fiveMinutes",
    ("CacheTTL", "1h"): "oneHour",
    ("ToolChoice", "none"): "noTools",
    ("WebFetchURLSource", "none"): "noURLs",
    ("WebFetchUserInputSource", "none"): "noURLs",
}

# Left out because the method called decides it.
OMITTED_FIELDS = {("CreateMessageParams", "stream")}

STRING_LITERAL_ENUMS = {"Model"}
KEYWORDS = {"as", "case", "class", "default", "do", "else", "enum", "extension", "false", "for", "func", "if", "import"}
KEYWORDS |= {"in", "init", "internal", "is", "let", "nil", "operator", "private", "protocol", "public", "repeat"}
KEYWORDS |= {"return", "self", "static", "struct", "switch", "throw", "throws", "true", "try", "var", "where", "while"}
ACRONYMS = {"id": "ID", "ids": "IDs", "url": "URL", "urls": "URLs", "json": "JSON"}


def camel(text):
    first, *rest = [word for word in re.split(r"[^A-Za-z0-9]+", text) if word]
    name = first.lower()
    for word in rest:
        # Keeps claude-opus-5-6 from reading as "opus 56".
        name += "_" if name[-1].isdigit() and word[0].isdigit() else ""
        name += ACRONYMS.get(word, word[0].upper() + word[1:])
    if name[0].isdigit():
        sys.exit(f"{text!r} starts with a digit: add it to CASE_NAMES")
    return name


def quoted(name):
    return f"`{name}`" if name in KEYWORDS else name


def literal(value):
    return json.dumps(value, ensure_ascii=False)


def doc(text):
    lines, in_code = [], False
    for line in (text or "").strip().splitlines():
        line = line.rstrip()
        if line.lstrip().startswith("```"):
            in_code = not in_code
            lines.append(line)
        elif in_code or not line:
            lines.append(line)
        else:
            indent = re.match(r"\s*(?:[-*] )?", line).group()
            lines += textwrap.wrap(
                line, 105, subsequent_indent=" " * len(indent), break_long_words=False, break_on_hyphens=False
            )
    return [f"/// {line}".rstrip() for line in lines]


class Generator:
    def __init__(self, schemas):
        self.schemas = schemas
        self.models, self.unions, self.enums = {}, {}, {}
        self.names = {}  # Swift name -> what it was made from
        self.done = set()
        self.inline = {}  # signature -> name
        self.unused = set(INLINE_NAMES)
        for name in sorted(self.schemas):
            if self.is_union(self.schemas[name]):
                self.inline.setdefault(self.signature(self.schemas[name]), self.swift_name(name))
        self.collect_inline_names()
        for root in ROOTS:
            self.reference(root)
        if self.unused:
            sys.exit(f"INLINE_NAMES has entries that match nothing: {sorted(self.unused)}")

    # Reading schemas

    @staticmethod
    def alternatives(schema):
        return [a for a in schema.get("oneOf") or schema.get("anyOf") or [] if a.get("type") != "null"]

    def is_union(self, schema):
        alternatives = self.alternatives(schema)
        return bool(alternatives) and not self.is_enum(schema)

    def is_enum(self, schema):
        if "enum" in schema:
            return True
        alternatives = self.alternatives(schema)
        return any("const" in a for a in alternatives) and all("const" in a or a == {"type": "string"} for a in alternatives)

    @staticmethod
    def is_nullable(schema):
        return any(a.get("type") == "null" for a in schema.get("anyOf", []) + schema.get("oneOf", []))

    def core(self, schema):
        """The schema without `null` and without unions of one."""
        while "$ref" not in schema and not self.is_enum(schema):
            alternatives = self.alternatives(schema)
            if len(alternatives) != 1:
                break
            schema = alternatives[0]
        return schema

    def signature(self, schema):
        """Equal for unions and enums that accept the same values."""
        if "enum" in schema:
            return "enum " + " ".join(sorted(schema["enum"]))
        members = []
        for member in map(self.core, self.alternatives(schema)):
            if "$ref" in member:
                members.append(member["$ref"].rsplit("/", 1)[1])
            elif member.get("type") == "array":
                items = self.core(member["items"])
                members.append(f"[{self.signature(items) if self.is_union(items) else items.get('$ref', items.get('type'))}]")
            else:
                members.append(str(member.get("type")))
        return "union " + " ".join(sorted(members))

    def walk(self, schema, path):
        schema = self.core(schema)
        yield path, schema
        for alternative in self.alternatives(schema):
            if alternative.get("type") == "array":
                yield from self.walk(alternative["items"], path + "[]")
        if schema.get("type") == "array":
            yield from self.walk(schema["items"], path + "[]")

    def collect_inline_names(self):
        for name in self.schemas:
            for field, schema in self.schemas[name].get("properties", {}).items():
                for path, inner in self.walk(schema, f"{name}.{field}"):
                    if path in INLINE_NAMES:
                        self.unused.discard(path)
                        signature = self.signature(inner)
                        if self.inline.setdefault(signature, INLINE_NAMES[path]) != INLINE_NAMES[path]:
                            sys.exit(f"{path} already has the name {self.inline[signature]}")

    # Names

    def swift_name(self, name):
        if name in RENAMES:
            return RENAMES[name]
        if name.startswith("Response"):
            name = name.removeprefix("Response")
        elif name.startswith("Request"):
            name = name.removeprefix("Request") + "Param"
        return re.sub(r"(?<!\d)_|_(?!\d)", "", name).replace("Url", "URL")

    def claim(self, name, source):
        if self.names.setdefault(name, source) != source:
            sys.exit(f"{name} is both {self.names[name]} and {source}")

    def case_name(self, type_name, value):
        name = CASE_NAMES.get((type_name, value)) or camel(value)
        if name in ("none", "unknown"):
            sys.exit(f"{type_name}.{name} is ambiguous: add it to CASE_NAMES")
        return name

    # Types

    def reference(self, name):
        swift = self.swift_name(name)
        if name in self.done:
            return swift
        self.done.add(name)
        schema = self.schemas[name]
        if not schema:
            return "JSONValue"
        if self.is_enum(schema):
            self.claim(swift, name)
            self.add_enum(swift, schema)
        elif self.is_union(schema):
            self.claim(swift, self.signature(schema))
            self.add_union(swift, schema, name)
        elif "properties" in schema:
            self.claim(swift, name)
            self.add_model(swift, schema, name)
        else:
            sys.exit(f"Don't know how to generate {name}")
        return swift

    def swift_type(self, schema, path):
        schema = self.core(schema)
        if "$ref" in schema:
            name = schema["$ref"].rsplit("/", 1)[1]
            return "JSONValue" if not self.schemas[name] else self.reference(name)
        if self.is_enum(schema) or self.is_union(schema):
            signature = self.signature(schema)
            name = self.inline.get(signature) or sys.exit(f"Add a name for {path} to INLINE_NAMES: {signature}")
            if name not in self.unions and name not in self.enums:
                named = [n for n in self.schemas if self.swift_name(n) == name]
                if named:
                    return self.reference(named[0])
                self.claim(name, signature)
                if self.is_enum(schema):
                    self.add_enum(name, schema)
                else:
                    self.add_union(name, schema, path)
            return name
        kind = schema.get("type")
        if kind == "array":
            return f"[{self.swift_type(schema['items'], path + '[]')}]"
        if kind == "object" and "properties" not in schema:
            values = schema.get("additionalProperties")
            values = self.swift_type(values, path + "{}") if isinstance(values, dict) and values else "JSONValue"
            return f"[String: {values}]"
        if not schema or kind is None:
            return "JSONValue"
        simple = {"string": "String", "integer": "Int", "number": "Double", "boolean": "Bool"}
        return simple.get(kind) or sys.exit(f"Don't know how to generate {path}: {schema}")

    def add_enum(self, name, schema):
        self.enums[name] = ""
        out = doc(schema.get("description"))
        conformances = "RawRepresentable, Codable, Hashable, Sendable"
        if name in STRING_LITERAL_ENUMS:
            conformances += ", ExpressibleByStringLiteral"
        out += [f"public struct {name}: {conformances} {{", "public let rawValue: String", ""]
        out += ["public init(rawValue: String) { self.rawValue = rawValue }"]
        if name in STRING_LITERAL_ENUMS:
            out += ["public init(stringLiteral value: String) { rawValue = value }"]
        out += [""]
        if "enum" in schema:
            members = [{"const": value} for value in schema["enum"]]
        else:
            members = [a for a in self.alternatives(schema) if "const" in a]
        for member in members:
            out += doc(member.get("description"))
            if member.get("deprecated"):
                message = member.get("x-stainless-deprecation-message", "")
                out += [f"@available(*, deprecated, message: {literal(message)})"]
            value = member["const"]
            out += [f"public static let {quoted(self.case_name(name, value))} = Self(rawValue: {literal(value)})"]
        self.enums[name] = "\n".join(out + ["}"])

    def add_union(self, name, schema, path):
        self.unions[name] = ""
        cases, tagged, untagged = [], [], []
        has_string, array_case, tag_key = False, None, None
        for member in map(self.core, self.alternatives(schema)):
            if "$ref" in member:
                source = member["$ref"].rsplit("/", 1)[1]
                target = self.schemas[source]
                swift = self.reference(source)
                properties = target["properties"]
                key = next((k for k in ("type", "role") if self.tag_values(properties.get(k))), None)
                if key is None:
                    case = swift[0].lower() + swift[1:]
                    untagged.append(case)
                else:
                    if tag_key not in (None, key):
                        sys.exit(f"{path} uses two discriminators")
                    tag_key = key
                    values = self.tag_values(properties[key])
                    case = self.case_name(name, values[0])
                    pattern = ", ".join(map(literal, values))
                    if key not in target.get("required", []):
                        pattern = "nil, " + pattern
                    tagged.append((pattern, case))
                cases.append((case, swift))
            elif member.get("type") == "string":
                has_string = True
                cases.append(("string", "String"))
            elif member.get("type") == "array":
                item = self.swift_type(member["items"], path + "[]")
                array_case = "results" if item.startswith("WebSearchResult") else "blocks"
                cases.append((array_case, f"[{item}]"))
            else:
                sys.exit(f"Don't know how to generate the union {path}")
        if len({case for case, _ in cases}) != len(cases) or len(untagged) > 1:
            sys.exit(f"The cases of {path} can't be told apart")

        literal_too = has_string and ", ExpressibleByStringLiteral" or ""
        out = doc(schema.get("description")) + [f"public enum {name}: Codable, Hashable, Sendable{literal_too} {{"]
        out += [f"case {quoted(case)}({swift})" for case, swift in cases]
        out += ["/// A value that this version of the package doesn't know.", "case unknown(JSONValue)", ""]
        if has_string:
            out += ["public init(stringLiteral value: String) { self = .string(value) }", ""]
        out += ["public init(from decoder: any Decoder) throws {"]
        if has_string:
            out += ["if let string = decoder.string {", "self = .string(string)", "return", "}"]
        if array_case:
            out += ["if decoder.isArray {", f"self = .{array_case}(try .init(from: decoder))", "return", "}"]
        if tagged:
            out += [f"switch decoder.tag({literal(tag_key)}) {{"]
            for pattern, case in sorted(tagged, key=lambda t: t[1]):
                out += [f"case {pattern}: self = .{case}(try .init(from: decoder))"]
            out += ["default: self = .unknown(try .init(from: decoder))", "}"]
        elif untagged:
            out += [f"self = .{untagged[0]}(try .init(from: decoder))"]
        else:
            out += ["self = .unknown(try .init(from: decoder))"]
        out += ["}", "", "public func encode(to encoder: any Encoder) throws {", "switch self {"]
        out += [f"case .{case}(let value): try value.encode(to: encoder)" for case, _ in cases]
        out += ["case .unknown(let value): try value.encode(to: encoder)", "}", "}"]
        self.unions[name] = "\n".join(out + ["}"])

    @staticmethod
    def tag_values(schema):
        if schema is None:
            return []
        options = [schema, *schema.get("anyOf", [])]
        return [o["const"] for o in options if "const" in o] or schema.get("enum", [])

    def add_model(self, name, schema, source):
        self.models[name] = ""
        required = schema.get("required", [])
        constants, fields = [], []
        for key, field in schema["properties"].items():
            if (source, key) in OMITTED_FIELDS:
                continue
            constant = self.tag_values(field)
            if constant and "enum" not in field and len(constant) == 1:
                constants.append((key, constant[0], key in required))
                continue
            swift = self.swift_type(field, f"{source}.{key}")
            default = field.get("default")
            optional = key not in required or self.is_nullable(field) or isinstance(default, (dict, list))
            initial = None
            if optional:
                swift += "?"
            elif default is not None:
                initial = literal(default)
                if isinstance(default, str) and swift != "String":
                    initial = f"{swift}(rawValue: {initial})"
            preset = initial
            if swift.endswith("Type") and "enum" in field and key == "type":
                preset = f".{self.case_name(swift, field['enum'][0])}"
            fields.append((key, camel(key), swift, optional, initial, preset, field.get("description")))

        out = doc(schema.get("description")) + [f"public struct {name}: Codable, Hashable, Sendable {{"]
        for _, prop, swift, _, _, _, description in fields:
            out += doc(description) + [f"public var {quoted(prop)}: {swift}"]
        out += [
            "/// Fields that have no property here. They are sent as they are, in place of a property for the same field.",
            "public var additionalFields: [String: JSONValue]",
            "",
        ]
        ordered = sorted(fields, key=lambda f: f[3] or f[5] is not None)
        parameters = [
            f"{quoted(prop)}: {swift}" + (" = nil" if optional else f" = {preset}" if preset else "")
            for _, prop, swift, optional, _, preset, _ in ordered
        ]
        parameters += ["additionalFields: [String: JSONValue] = [:]"]
        out += [f"public init({', '.join(parameters)}) {{"]
        out += [f"self.{prop} = {quoted(prop)}" for _, prop, *_ in fields]
        out += ["self.additionalFields = additionalFields", "}", ""]

        out += ["public init(from decoder: any Decoder) throws {"]
        out += [f"{'var' if any(f[3] or f[4] for f in fields) else 'let'} fields = try FieldDecoder(decoder)"]
        for key, prop, _, optional, initial, _, _ in fields:
            if optional:
                out += [f"{quoted(prop)} = fields.optional({literal(key)})"]
            elif initial:
                out += [f"{quoted(prop)} = fields.optional({literal(key)}) ?? {initial}"]
            else:
                out += [f"{quoted(prop)} = try fields.required({literal(key)})"]
        known = [key for key, _, _ in constants] + [field[0] for field in fields]
        out += [f"additionalFields = try fields.others(than: [{', '.join(map(literal, known))}])", "}", ""]

        out += ["public func encode(to encoder: any Encoder) throws {"]
        mutable = "var" if fields or any(always for *_, always in constants) else "_"
        if mutable == "var":
            out += ["var fields = try FieldEncoder(encoder, additionalFields: additionalFields)"]
        else:
            out += ["_ = try FieldEncoder(encoder, additionalFields: additionalFields)"]
        out += [f"try fields.encode({literal(value)}, for: {literal(key)})" for key, value, always in constants if always]
        out += [f"try fields.encode({quoted(prop)}, for: {literal(key)})" for key, prop, *_ in fields]
        self.models[name] = "\n".join(out + ["}", "}"])


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    data = Path(sys.argv[1]).read_bytes()
    if sys.argv[1].endswith(".gz"):
        data = gzip.decompress(data)
    generator = Generator(json.loads(data)["components"]["schemas"])
    header = "// Generated by Scripts/generate_types.py. Do not edit.\n"
    # Version numbers need underscores: claudeOpus5_6.
    header += "// swift-format-ignore-file: AlwaysUseLowerCamelCase\n"
    header += f"// Spec SHA-256: {hashlib.sha256(data).hexdigest()}\n"
    OUTPUT.mkdir(parents=True, exist_ok=True)
    for file, types in (("Models", generator.models), ("Unions", generator.unions), ("Enums", generator.enums)):
        body = "\n\n".join(types[name] for name in sorted(types))
        (OUTPUT / f"{file}.swift").write_text(f"{header}\n{body}\n", encoding="utf-8")
        print(f"{file}.swift: {len(types)} types")


if __name__ == "__main__":
    main()
