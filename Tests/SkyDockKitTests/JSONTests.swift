import Foundation
import Testing
@testable import SkyDockKit

@Suite struct JSONTests {
    @Test func preservesKeyOrderAndNumberLiterals() throws {
        let input = #"{"z":1,"a":{"y":1.50,"b":[1e10,-0.0,12345678901234567890]},"m":null}"#
        let pretty = try JSONFormatter.prettyPrint(input)
        #expect(pretty == """
        {
          "z": 1,
          "a": {
            "y": 1.50,
            "b": [
              1e10,
              -0.0,
              12345678901234567890
            ]
          },
          "m": null
        }
        """)
        #expect(try JSONFormatter.minify(pretty) == input)
    }

    @Test func stringsAndEscapes() throws {
        let value = try JSONParser.parse(#"{"s":"a\"b\\c\né😀/"}"#)
        #expect(value["s"]?.stringValue == "a\"b\\c\né😀/")
        #expect(JSONFormatter.string(from: value, style: .compact) == #"{"s":"a\"b\\c\né😀/"}"#)
    }

    @Test func controlCharactersAreEscaped() {
        #expect(JSONFormatter.escape("a\u{01}b\tc") == #""a\u0001b\tc""#)
    }

    @Test func invalidJSONThrows() throws {
        #expect(throws: (any Error).self) { try JSONParser.parse(#"{"a":}"#) }
        #expect(throws: (any Error).self) { try JSONParser.parse(#"{"a":1,}"#) }
        #expect(throws: (any Error).self) { try JSONParser.parse("[1 2]") }
        #expect(throws: (any Error).self) { try JSONParser.parse("01") }
        #expect(throws: (any Error).self) { try JSONParser.parse("\"unterminated") }
        #expect(throws: (any Error).self) { try JSONParser.parse("{} extra") }
        let tooDeep = JSONParser.maxNestingDepth + 1
        #expect(throws: (any Error).self) { try JSONParser.parse(String(repeating: "[", count: tooDeep) + String(repeating: "]", count: tooDeep)) }
        // A pasted wall of brackets is rejected without exhausting the (small) stack of a background thread.
        #expect(!JSONParser.isStructuredJSON(String(repeating: "[", count: 200_000)))
        let deepest = JSONParser.maxNestingDepth
        let nested = try JSONParser.parse(String(repeating: "[", count: deepest) + String(repeating: "]", count: deepest))
        #expect(JSONFormatter.string(from: nested, style: .compact).count == deepest * 2)
    }

    @Test func emptyContainersAndScalars() throws {
        #expect(try JSONFormatter.prettyPrint("{ }") == "{}")
        #expect(try JSONFormatter.prettyPrint("[ ]") == "[]")
        #expect(try JSONParser.parse("true") == .bool(true))
        #expect(!JSONParser.isStructuredJSON("42"))
        #expect(JSONParser.isStructuredJSON("  [1, 2]  "))
    }

    @Test func settingAndRemovingKeys() throws {
        let v = try JSONParser.parse(#"{"a":1,"b":2}"#)
        #expect(JSONFormatter.string(from: v.setting("a", to: .number("5")), style: .compact) == #"{"a":5,"b":2}"#)
        #expect(JSONFormatter.string(from: v.setting("c", to: .null), style: .compact) == #"{"a":1,"b":2,"c":null}"#)
        #expect(JSONFormatter.string(from: v.removing("a"), style: .compact) == #"{"b":2}"#)
    }
}

@Suite struct TransformTests {
    @Test func base64RoundTripAndURLSafe() throws {
        let encoded = try TextTransform.base64Encode.apply("SkyDock ✈︎")
        #expect(try TextTransform.base64Decode.apply(encoded) == "SkyDock ✈︎")
        // URL-safe without padding
        #expect((Base64.decodeToString("aGk_", urlSafe: true).map { Array($0.utf8) }) == [0x68, 0x69, 0x3F])
        #expect(throws: (any Error).self) { try TextTransform.base64Decode.apply("not base64!!") }
    }

    @Test func uRLEncoding() throws {
        #expect(try TextTransform.urlEncode.apply("a b&c=d/é") == "a%20b%26c%3Dd%2F%C3%A9")
        #expect(try TextTransform.urlDecode.apply("a+b%26c") == "a b&c")
    }

    @Test func jWTDecode() throws {
        // {"alg":"HS256","typ":"JWT"} . {"sub":"1234567890","name":"John Doe","iat":1516239022}
        let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIiwiaWF0IjoxNTE2MjM5MDIyfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
        #expect(ContentClassifier.classify(jwt) == .jwt)
        let out = try TextTransform.decodeJWT.apply(jwt)
        #expect(out.contains("\"alg\": \"HS256\""))
        #expect(out.contains("\"name\": \"John Doe\""))
        #expect(out.contains("iat: 2018-01-18"))
    }

    @Test func timestamps() throws {
        #expect(TimestampConverter.date(fromEpoch: "1700000000") != nil)
        #expect(TimestampConverter.date(fromEpoch: "1700000000000") != nil)
        #expect(TimestampConverter.date(fromEpoch: "12345") == nil)
        #expect(TimestampConverter.date(fromEpoch: "99999999999999999") == nil)
        let out = try TextTransform.epochToDate.apply("1700000000")
        #expect(out.contains("2023-11-14T22:13:20Z"))
        #expect(try TextTransform.dateToEpoch.apply("2023-11-14T22:13:20Z") == "1700000000")
    }

    @Test func caseConversions() throws {
        #expect(TextTransform.words("parseHTTPServer value-name_two") == ["parse", "HTTP", "Server", "value", "name", "two"])
        #expect(try TextTransform.camelCase.apply("Hello big world") == "helloBigWorld")
        #expect(try TextTransform.snakeCase.apply("helloBigWorld") == "hello_big_world")
        #expect(try TextTransform.kebabCase.apply("Hello Big_World") == "hello-big-world")
        #expect(try TextTransform.titleCase.apply("hello WORLD") == "Hello World")
    }

    @Test func lineTools() throws {
        #expect(try TextTransform.sortLines.apply("b\na10\na2") == "a2\na10\nb")
        #expect(try TextTransform.uniqueLines.apply("a\nb\na") == "a\nb")
        #expect(try TextTransform.joinLines.apply(" a \n\n b ") == "a b")
        #expect(try TextTransform.trimWhitespace.apply("  a  \n b \n") == "a\nb")
        #expect(try TextTransform.countStats.apply("hi there\nyou") == "12 characters · 3 words · 2 lines · 12 bytes")
    }

    @Test func escapeUnescape() throws {
        let escaped = try TextTransform.escapeJSONString.apply("say \"hi\"\n")
        #expect(escaped == #""say \"hi\"\n""#)
        #expect(try TextTransform.unescapeJSONString.apply(escaped) == "say \"hi\"\n")
        #expect(try TextTransform.unescapeJSONString.apply(#"tab\there"#) == "tab\there")
    }

    @Test func sHA256KnownVectors() {
        #expect(SHA256.hexDigest(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(SHA256.hexDigest(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(SHA256.hexDigest(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        #expect(SHA256.hexDigest(Data(repeating: 0x61, count: 1000)) == "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
    }

    @Test func colorConversion() throws {
        #expect(try TextTransform.colorConvert.apply("#FF8800") == "#FF8800\nrgb(255, 136, 0)\nhsl(32, 100%, 50%)")
        #expect(RGBA(hex: "#0f08")?.rgbString == "rgba(0, 255, 0, 0.53)")
        #expect(RGBA(hex: "#12345") == nil)
    }

    @Test func failingTransformsThrow() throws {
        #expect(throws: (any Error).self) { try TextTransform.formatJSON.apply("{nope") }
        #expect(throws: (any Error).self) { try TextTransform.epochToDate.apply("hello") }
        #expect(throws: (any Error).self) { try TextTransform.colorConvert.apply("blue") }
    }
}

@Suite struct ClassifierTests {
    @Test func kinds() {
        #expect(ContentClassifier.classify("https://example.com/a?b=c") == .url)
        #expect(ContentClassifier.classify("someone@example.co") == .email)
        #expect(ContentClassifier.classify("#1e90ff") == .hexColor)
        #expect(ContentClassifier.classify("E621E1F8-C36C-495A-93FC-0C247A3E6E5F") == .uuid)
        #expect(ContentClassifier.classify("1700000000") == .timestamp)
        #expect(ContentClassifier.classify("3.14") == .number)
        #expect(ContentClassifier.classify("~/Projects/skydock") == .filePath)
        #expect(ContentClassifier.classify("{\"a\": [1, 2]}") == .json)
        #expect(ContentClassifier.classify("U2t5IERvY2sgaXMgYXdlc29tZQ==") == .base64)
        #expect(ContentClassifier.classify("func hello() {\n  return 1;\n}\nlet x = 2") == .code)
        #expect(ContentClassifier.classify("just some words") == .text)
        #expect(ContentClassifier.classify("line one\nline two") == .multiline)
    }

    @Test func notFooledByLookalikes() {
        #expect(ContentClassifier.classify("hello@") != .email)
        #expect(ContentClassifier.classify("http:// not a url") != .url)
        #expect(!ContentClassifier.isLikelyBase64("abcd"))
        #expect(!ContentClassifier.isHexColor("#ggg"))
    }

    @Test func suggestionsAreApplicable() throws {
        for kind in ContentKind.allCases {
            #expect(!(TextTransform.suggestions(for: kind).isEmpty), "no suggestions for \(kind)")
        }
    }
}
