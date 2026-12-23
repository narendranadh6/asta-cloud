import Foundation
import XCTest
#if canImport(HaloCore)
@testable import HaloCore
#else
@testable import Halo
#endif

@MainActor
final class RecordingOpener: ExternalOpener {
    var installed: Set<String> = []
    var opens = true
    private(set) var opened: [URL] = []
    func canOpen(_ url: URL) -> Bool { installed.contains(url.scheme ?? "") }
    func open(_ url: URL) async -> Bool {
        opened.append(url)
        return opens
    }
}

final class ExternalPlayRequestTests: XCTestCase {
    private func subject(_ text: String) -> ExternalPlayRequest.Subject? {
        ExternalPlayRequest.parse(text)?.subject
    }

    func testFindsTheSongToSearchFor() {
        XCTAssertEqual(subject("Halo, play Samajavaragamana on YouTube"), .query("Samajavaragamana"))
        XCTAssertEqual(subject("open Butta Bomma in Brave please"), .query("Butta Bomma"))
        XCTAssertEqual(subject("play the song Kurchi Madathapetti on youtube"), .query("Kurchi Madathapetti"))
        XCTAssertEqual(subject("Anirudh songs YouTube lo pettu"), .query("Anirudh songs"))
        XCTAssertEqual(subject("search Arijit Singh songs on YouTube using Brave"), .query("Arijit Singh songs"))
        XCTAssertEqual(subject("సామజవరగమన యూట్యూబ్‌లో ప్లే చెయ్యి"), .query("సామజవరగమన"))
        XCTAssertEqual(subject("బ్రేవ్ లో బుట్ట బొమ్మ పెట్టు"), .query("బుట్ట బొమ్మ"))
    }

    func testThisSongMeansTheOnePlaying() {
        XCTAssertEqual(subject("open this in Brave"), .currentSong)
        XCTAssertEqual(subject("play this song on YouTube"), .currentSong)
        XCTAssertEqual(subject("idi YouTube lo pettu"), .currentSong)
        XCTAssertEqual(subject("open YouTube"), .nothing)
    }

    func testOtherCommandsAreNotHandoffs() {
        XCTAssertNil(ExternalPlayRequest.parse("play some energetic Telugu songs"))
        XCTAssertNil(ExternalPlayRequest.parse("bravery songs"))  // whole words only
        XCTAssertNil(ExternalPlayRequest.parse("not too much Anirudh"))
    }
}

@MainActor
final class YouTubeHandoffTests: XCTestCase {
    func testLinksForBraveYouTubeAndTheWeb() {
        let page = YouTubeHandoff.searchURL(for: "butta bomma & co")
        XCTAssertEqual(page.absoluteString, "https://m.youtube.com/results?search_query=butta%20bomma%20%26%20co")
        let brave = YouTubeHandoff.braveURL(opening: page)
        XCTAssertEqual(brave.scheme, "brave")
        XCTAssertEqual(brave.host, "open-url")
        let inner = URLComponents(url: brave, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "url" }?.value
        XCTAssertEqual(inner, page.absoluteString)  // the whole page survives as one parameter
        XCTAssertEqual(YouTubeHandoff.youtubeAppURL(for: "x y").absoluteString,
                       "youtube://www.youtube.com/results?search_query=x%20y")
    }

    func testBraveFirstThenYouTubeThenTheBrowser() async {
        let opener = RecordingOpener()
        opener.installed = ["brave", "youtube"]
        let first = await YouTubeHandoff.open(query: "song", with: opener)
        XCTAssertEqual(first, .brave)
        opener.installed = ["youtube"]
        let second = await YouTubeHandoff.open(query: "song", with: opener)
        XCTAssertEqual(second, .youtube)
        opener.installed = []
        let third = await YouTubeHandoff.open(query: "song", with: opener)
        XCTAssertEqual(third, .browser)
        XCTAssertEqual(opener.opened.map(\.scheme), ["brave", "youtube", "https"])
        opener.opens = false
        let none = await YouTubeHandoff.open(query: "song", with: opener)
        XCTAssertNil(none)
    }

    func testTheSearchForASongInHalo() {
        var track = makeTrack(1)
        track.title = "Butta Bomma (Audius Exclusive)"
        track.artist = "@Thaman"
        XCTAssertEqual(YouTubeHandoff.query(for: track), "Butta Bomma Thaman")
    }

    private func makeDrive() -> (DriveSession, PlayerController, FakeEngine, RecordingSpeaker, RecordingOpener) {
        let engine = FakeEngine()
        let player = PlayerController(engine: engine)
        let speaker = RecordingSpeaker()
        let drive = DriveSession(api: FakeMusicAPI(), player: player, speaker: speaker)
        let opener = RecordingOpener()
        opener.installed = ["brave"]
        drive.externalOpener = opener
        drive.start()
        return (drive, player, engine, speaker, opener)
    }

    func testSayingItOpensBraveAndPausesHalo() async {
        let (drive, player, engine, speaker, opener) = makeDrive()
        await drive.handle("Halo, play some energetic Telugu songs")
        engine.startPlaying()
        XCTAssertTrue(player.isPlaying)

        await drive.handle("play Samajavaragamana on YouTube")
        XCTAssertEqual(opener.opened.first?.scheme, "brave")
        XCTAssertFalse(player.isPlaying)  // never two songs at once
        XCTAssertEqual(speaker.said.last, "Opening Samajavaragamana on YouTube in Brave.")
        XCTAssertEqual(drive.voiceState, .done)
    }

    func testThisSongOpensTheOnePlaying() async {
        let (drive, player, _, speaker, opener) = makeDrive()
        await drive.handle("open this in Brave")
        XCTAssertTrue(opener.opened.isEmpty)
        XCTAssertEqual(speaker.said.last, "Nothing is playing. Which song should I open on YouTube?")

        await drive.handle("play some energetic Telugu songs")
        let playing = try? XCTUnwrap(player.currentTrack)
        await drive.handle("open this in Brave")
        let url = try? XCTUnwrap(opener.opened.last)
        XCTAssertTrue(url?.absoluteString.contains(
            YouTubeHandoff.searchURL(for: YouTubeHandoff.query(for: playing!)).absoluteString
                .addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~")))!) == true)
    }

    func testTeluguRequestGetsATeluguReply() async {
        let (drive, _, _, speaker, _) = makeDrive()
        await drive.handle("సామజవరగమన యూట్యూబ్‌లో ప్లే చెయ్యి")
        XCTAssertEqual(speaker.said.last, "సామజవరగమన Braveలో తెరుస్తున్నాను.")
    }

    func testAFailedOpenKeepsHaloPlaying() async {
        let (drive, player, engine, speaker, opener) = makeDrive()
        await drive.handle("play some energetic Telugu songs")
        engine.startPlaying()
        opener.opens = false
        await drive.handle("play Butta Bomma on YouTube")
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(speaker.said.last, "I couldn't open YouTube.")
    }
}
