import Foundation
import ServiceTesting
import Testing

struct FramingTests {

    @Test
    func `lines drop their terminators and wait for a whole line`() {
        var buffer = Array("OK 1\r\nPART".utf8)
        #expect(MessageFraming.lines.decode(&buffer) == Data("OK 1".utf8))
        #expect(MessageFraming.lines.decode(&buffer) == nil)
        #expect(buffer == Array("PART".utf8))
        #expect(MessageFraming.lines.encode(Data("GET a".utf8)) == Data("GET a\n".utf8))
    }

    @Test
    func `length prefixes round trip binary payloads`() {
        let payload = Data([0, 10, 255, 13])
        var buffer = Array(MessageFraming.lengthPrefixed.encode(payload))
        #expect(buffer.prefix(4) == [0, 0, 0, 4])
        let partial = Array(buffer.prefix(6))
        var waiting = partial
        #expect(MessageFraming.lengthPrefixed.decode(&waiting) == nil, "Half a message isn't a message")
        #expect(MessageFraming.lengthPrefixed.decode(&buffer) == payload)
        #expect(buffer.isEmpty)
    }
}
