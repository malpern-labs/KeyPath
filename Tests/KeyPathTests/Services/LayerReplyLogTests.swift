@testable import KeyPathAppKit
import Testing

struct LayerReplyLogTests {
    @Test func onlyANewLayerAnswerIsLogged() {
        let base = #"{"CurrentLayerName":{"name":"base"}}"#
        let nav = #"{"CurrentLayerName":{"name":"nav"}}"#
        let press = #"{"KeyInput":{"key":"h","action":"Press","t":1}}"#
        var log = LayerReplyLog()
        let logged = [base, base, press, press, base, nav, nav, base].map { log.isNews($0) }
        #expect(logged == [true, false, true, true, false, true, false, true])
    }
}
