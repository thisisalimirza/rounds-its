//
//  HospitalBetaTests.swift
//  RoundsTests
//
//  The hand-over into Rounds Hospital must go straight to the www host:
//  getrounds.app redirects there, and WebKit drops the Authorization header on
//  that redirect, so the server would see no token.
//

import Testing
import Foundation
@testable import Rounds

@MainActor
struct HospitalBetaTests {

    @Test func handOverGoesStraightToTheWwwHost() {
        #expect(HospitalBeta.origin.host == "www.getrounds.app")
        let request = HospitalWebModel.handoffRequest(accessToken: "abc.def.ghi")
        #expect(request.url?.host == "www.getrounds.app")
        #expect(request.url?.path == HospitalBeta.handoffPath)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer abc.def.ghi")
        #expect(request.url?.query?.contains("abc") == false)
    }
}
