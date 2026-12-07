import Foundation
import Testing
@testable import LibreTVCore

@Suite struct CMSParserTests {
    let source = VodSource(name: "示例", url: "https://example.com/api.php/provide/vod")

    @Test func prefersLineWithM3U8() {
        let playURL = "第1集$https://a.com/share/1#第2集$https://a.com/share/2$$$第1集$https://b.com/1/index.m3u8#第2集$https://b.com/2/index.m3u8"
        let episodes = CMSParser.extractEpisodes(playURL: playURL)
        #expect(episodes == [
            Episode(name: "第1集", url: "https://b.com/1/index.m3u8"),
            Episode(name: "第2集", url: "https://b.com/2/index.m3u8"),
        ])
    }

    @Test func parsesSearchListWithLooseTypesAndNullList() throws {
        let json: [String: Any] = [
            "pagecount": 3,
            "list": [["vod_id": 42, "vod_name": "庆余年", "vod_year": 2019, "type_name": "国产剧"]],
        ]
        let parsed = try CMSParser.parseSearchList(json, source: source)
        #expect(parsed.pageCount == 3)
        #expect(parsed.hits.first?.vodId == "42")
        #expect(parsed.hits.first?.year == "2019")
        #expect(try CMSParser.parseSearchList(["list": NSNull()], source: source).hits.isEmpty)
    }

    @Test func detailFallsBackToM3U8InDescription() throws {
        let json: [String: Any] = ["list": [["vod_name": "X", "vod_play_url": "", "vod_content": "<p>播放$https://c.com/x.m3u8</p>"]]]
        let detail = try CMSParser.parseDetail(json)
        #expect(detail.episodes.map(\.url) == ["https://c.com/x.m3u8"])
        #expect(detail.desc == "播放$https://c.com/x.m3u8")
    }
}

@Suite struct TitleMatchingTests {
    @Test func ignoresPunctuation() {
        #expect(TitleMatching.isRelevant("摔跤吧!爸爸", query: "摔跤吧！爸爸"))
        #expect(!TitleMatching.isRelevant("爸爸去哪儿", query: "摔跤吧！爸爸"))
    }

    @Test func seasonNumbersMustMatch() {
        #expect(TitleMatching.isRelevant("庆余年第二季", query: "庆余年2"))
        #expect(!TitleMatching.isRelevant("庆余年第一季", query: "庆余年2"))
        #expect(!TitleMatching.isRelevant("某剧12", query: "某剧1"))
    }

    @Test func multiWordQueryNeedsEveryWord() {
        #expect(TitleMatching.isRelevant("The Last of Us", query: "last us"))
        #expect(!TitleMatching.isRelevant("The Last Kingdom", query: "last us"))
    }
}

@Suite struct SourceListParserTests {
    @Test func parsesLibreTVSourceListAndDedupes() throws {
        let json = #"{"name":"我的源","sources":[{"name":"A","url":"https://a.com/api.php/provide/vod/"},{"url":"https://a.com/api.php/provide/vod?"},{"name":"bad","url":"ftp://x"}]}"#
        let payload = try SourceListParser.parse(Data(json.utf8))
        #expect(payload.name == "我的源")
        #expect(payload.sources.map(\.url) == ["https://a.com/api.php/provide/vod"])
    }

    @Test func parsesTVBoxConfigWithCommentsAndTrailingCommas() throws {
        let json = """
        {
          // shared config
          "sites": [
            {"name": "CMS", "type": 1, "api": "https://b.com/api.php/provide/vod",},
            {"name": "Spider", "type": 3, "api": "csp_Foo"},
            {"name": "XML", "type": 0, "api": "https://c.com/api.php/provide/vod/at/xml"},
          ],
        }
        """
        let payload = try SourceListParser.parse(Data(json.utf8))
        #expect(payload.sources.map(\.name) == ["CMS"])
    }
}

@Suite struct M3U8AdFilterTests {
    func segments(_ prefix: String, count: Int, seconds: Double) -> [String] {
        (0..<count).flatMap { ["#EXTINF:\(seconds),", "\(prefix)\($0).ts"] }
    }

    @Test func dropsURLMarkedAdGroupAnywhere() {
        let playlist = (["#EXTM3U", "#EXT-X-TARGETDURATION:10"]
            + segments("main/a", count: 3, seconds: 10)
            + ["#EXT-X-DISCONTINUITY"] + segments("/video/adjump/time/", count: 2, seconds: 5)
            + ["#EXT-X-DISCONTINUITY"] + segments("main/b", count: 3, seconds: 10)
            + ["#EXT-X-ENDLIST"]).joined(separator: "\n")
        let filtered = M3U8AdFilter.stripAdGroups(playlist)
        #expect(!filtered.contains("adjump"))
        #expect(filtered.contains("main/b2.ts"))
        #expect(filtered.components(separatedBy: "#EXT-X-DISCONTINUITY").count == 2)
    }

    @Test func dropsShortLeadGroup() {
        let playlist = (["#EXTM3U", "#EXT-X-DISCONTINUITY"] + segments("ad", count: 3, seconds: 5)
            + ["#EXT-X-DISCONTINUITY"] + segments("main", count: 30, seconds: 10)
            + ["#EXT-X-ENDLIST"]).joined(separator: "\n")
        let filtered = M3U8AdFilter.stripAdGroups(playlist)
        #expect(!filtered.contains("ad0.ts"))
        #expect(filtered.contains("main0.ts"))
        #expect(!filtered.contains("#EXT-X-DISCONTINUITY"))
    }

    @Test func keepsUniformChunking() {
        var lines = ["#EXTM3U"]
        for chunk in 0..<6 { lines += ["#EXT-X-DISCONTINUITY"] + segments("c\(chunk)-", count: 5, seconds: 6) }
        let playlist = lines.joined(separator: "\n")
        #expect(M3U8AdFilter.stripAdGroups(playlist).contains("c0-0.ts"))
    }

    @Test func dropsShortInterstitialBetweenLongGroups() {
        let playlist = (["#EXTM3U"] + segments("p1-", count: 20, seconds: 10)
            + ["#EXT-X-DISCONTINUITY"] + segments("x", count: 3, seconds: 6)
            + ["#EXT-X-DISCONTINUITY"] + segments("p2-", count: 20, seconds: 10)).joined(separator: "\n")
        let filtered = M3U8AdFilter.stripAdGroups(playlist)
        #expect(!filtered.contains("x0.ts"))
        #expect(filtered.contains("p2-0.ts"))
    }
}

@Suite struct M3U8RewriterTests {
    @Test func wrapsVariantPlaylistsAndAbsolutizesSegments() {
        let base = URL(string: "https://cdn.com/v/index.m3u8")!
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000\n1000k/hls/mixed.m3u8"
        let rewritten = M3U8Rewriter.rewrite(master, baseURL: base, wrapPlaylist: HLSProxyScheme.wrap)
        #expect(rewritten.hasSuffix("ltv-https://cdn.com/v/1000k/hls/mixed.m3u8"))

        let media = "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"key.key\"\n#EXTINF:4,\nseg0.ts"
        let rewrittenMedia = M3U8Rewriter.rewrite(media, baseURL: base, wrapPlaylist: HLSProxyScheme.wrap)
        #expect(rewrittenMedia.contains("URI=\"https://cdn.com/v/key.key\""))
        #expect(rewrittenMedia.hasSuffix("https://cdn.com/v/seg0.ts"))
    }

    @Test func schemeRoundTrips() {
        let url = URL(string: "http://a.com/x/index.m3u8?t=1")!
        #expect(HLSProxyScheme.unwrap(HLSProxyScheme.wrap(url)) == url)
    }
}

@Suite struct SearchAggregationTests {
    @Test func mergesSameTitleAcrossSourcesAndRanksExactFirst() {
        func hit(_ source: String, _ id: String, _ name: String, year: String? = nil) -> SearchHit {
            SearchHit(sourceName: source, sourceURL: "https://\(source).com", vodId: id, name: name, year: year)
        }
        let groups = SearchAggregation.group([
            hit("a", "1", "三体前传", year: "2024"),
            hit("a", "2", "三体", year: "2023"),
            hit("b", "9", "三体 ", year: "2023"),
            hit("c", "5", "三体"),
        ], query: "三体")
        #expect(groups.first?.title == "三体")
        #expect(groups.first?.hits.count == 3)
        #expect(groups.count == 2)
    }
}

@Suite struct SeriesTests {
    func group(_ title: String, year: String? = nil) -> SearchGroup {
        SearchGroup(id: title, title: title, year: year, hits: [SearchHit(sourceName: "a", sourceURL: "https://a.com", vodId: title, name: title)])
    }

    @Test func findsOtherSeasonsInOrderAndSkipsSpinoffsAndClips() {
        let groups = ["庆余年第三季", "庆余年之帝王业", "庆余年第二季", "庆余年[电影解说]", "庆余年", "庆余年第二季粤语"].map { group($0) }
        let series = SearchAggregation.seriesEntries(groups, currentTitle: "庆余年第二季")
        #expect(series.map(\.title) == ["庆余年", "庆余年第二季粤语", "庆余年第三季"])
    }

    @Test func findsFilmSequelsWrittenWithoutSpace() {
        let groups = ["流浪地球", "流浪地球2", "流浪地球3", "流浪地球之后"].map { group($0) }
        #expect(SearchAggregation.seriesEntries(groups, currentTitle: "流浪地球2").map(\.title) == ["流浪地球", "流浪地球3"])
    }

    @Test func noSeriesForStandaloneTitle() {
        #expect(SearchAggregation.seriesEntries([group("1917"), group("狂飙"), group("狂飙者")], currentTitle: "狂飙").isEmpty)
        #expect(TitleMatching.sequelInfo("1917") == nil)
    }
}

@Suite struct SourceHealthTests {
    @Test func pausesAfterRepeatedFailuresWithGrowingBackoffAndResumesOnSuccess() {
        let now = Date(timeIntervalSince1970: 0)
        var h = SourceHealth()
        h.recordSearch(succeeded: false, at: now)
        h.recordSearch(succeeded: false, at: now)
        #expect(!h.isPaused(at: now))
        h.recordSearch(succeeded: false, at: now)
        #expect(h.isPaused(at: now.addingTimeInterval(29 * 60)))
        #expect(!h.isPaused(at: now.addingTimeInterval(31 * 60)))
        h.recordSearch(succeeded: false, at: now)
        #expect(h.isPaused(at: now.addingTimeInterval(59 * 60)))
        for _ in 0..<20 { h.recordSearch(succeeded: false, at: now) }
        #expect(!h.isPaused(at: now.addingTimeInterval(24 * 3600 + 1)))
        h.recordSearch(succeeded: true, at: now)
        #expect(!h.isPaused(at: now))
    }
}

@Suite struct VideoResolutionTests {
    @Test func readsHighestVariantFromMasterPlaylist() {
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=1280x720
        720/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1920x1080
        1080/index.m3u8
        """
        #expect(VideoResolution.height(fromMasterPlaylist: master) == 1080)
        #expect(VideoResolution.height(fromMasterPlaylist: "#EXT-X-STREAM-INF:BANDWIDTH=6000000\nhd.m3u8") == 1080)
    }

    @Test func readsSPSFromTransportStreamPacket() {
        // SPS from a real 1440x1080 H.264 stream, wrapped in one 188-byte TS packet.
        let sps: [UInt8] = [0x67, 0x64, 0x00, 0x28, 0xAC, 0xD9, 0x40, 0x5A, 0x02, 0x27, 0xE5, 0xC0, 0x5A, 0x80, 0x80, 0x80,
                            0xA0, 0x00, 0x00, 0x7D, 0x20, 0x00, 0x17, 0x70, 0x01, 0xE3, 0x06, 0x32, 0xC0]
        var packet: [UInt8] = [0x47, 0x41, 0x00, 0x10, 0x00, 0x00, 0x00, 0x01] + sps + [0x00, 0x00, 0x01, 0x68]
        packet += Array(repeating: 0xFF, count: 188 - packet.count)
        #expect(VideoResolution.height(fromTransportStream: Data(packet)) == 1080)
    }
}

@Suite struct HLSDownloadPlanTests {
    let base = URL(string: "https://cdn.example.com/v/1/index.m3u8")!

    @Test func mapsEveryResourceToALocalFile() {
        let playlist = """
        #EXTM3U
        #EXT-X-TARGETDURATION:6
        #EXT-X-KEY:METHOD=AES-128,URI="key.key",IV=0x1
        #EXTINF:6.0,
        seg-1.ts
        #EXTINF:6.0,
        https://other.example.com/seg-2.png
        #EXT-X-BYTERANGE:100@0
        #EXTINF:2.0,
        all.ts
        #EXT-X-BYTERANGE:100@100
        #EXTINF:2.0,
        all.ts
        #EXT-X-ENDLIST
        """
        let plan = HLSDownloadPlan(mediaPlaylist: playlist, baseURL: base)
        #expect(plan.resources.map(\.file) == ["key1.bin", "s00001.ts", "s00002.ts", "s00003.ts"])
        #expect(plan.resources.map(\.url) == [
            "https://cdn.example.com/v/1/key.key", "https://cdn.example.com/v/1/seg-1.ts",
            "https://other.example.com/seg-2.png", "https://cdn.example.com/v/1/all.ts",
        ])
        #expect(plan.playlist.contains("#EXT-X-KEY:METHOD=AES-128,URI=\"key1.bin\",IV=0x1"))
        // A byte-range resource is fetched once and both ranges point into the same file.
        #expect(plan.playlist.components(separatedBy: "s00003.ts").count == 3)
        #expect(!plan.playlist.contains("cdn.example.com"))
    }

    @Test func picksTheHighestBandwidthVariant() {
        let master = """
        #EXTM3U
        #EXT-X-STREAM-INF:AVERAGE-BANDWIDTH=9000000,BANDWIDTH=800000,RESOLUTION=640x360
        low/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080
        high/index.m3u8
        """
        #expect(HLSDownloadPlan.bestVariant(masterPlaylist: master, baseURL: base)?.absoluteString == "https://cdn.example.com/v/1/high/index.m3u8")
    }
}

@Suite struct DoubanCatalogTests {
    private func params(_ query: DoubanBrowseQuery) -> [String: String] {
        let items = URLComponents(url: query.url(start: 0, count: 30)!, resolvingAgainstBaseURL: false)!.queryItems!
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    @Test func unsetGenreFallsBackToTheChannelTag() {
        // An empty tags param makes Douban return its 8-item homepage feed instead of the channel.
        #expect(params(DoubanBrowseQuery(channel: "tv"))["tags"] == "电视剧")
        var query = DoubanBrowseQuery(channel: "tv", sort: .hot)
        query[.genre] = "悬疑"
        query[.region] = "韩国"
        let p = params(query)
        #expect(p["tags"] == "悬疑,韩国")
        #expect(p["selected_categories"] == #"{"地区":"韩国","形式":"电视剧","类型":"悬疑"}"#)
        #expect(p["sort"] == "U")
    }

    @Test func qualityMatchingNeedsTheSameTitleAndCloseYear() {
        let hit = { (name: String, year: String?) in SearchHit(sourceName: "s", sourceURL: "u", vodId: name + (year ?? ""), name: name, year: year) }
        let hits = [hit("沙丘2", "2024"), hit("沙丘 2", "2025"), hit("沙丘2", "2021"), hit("沙丘2解说", "2024"), hit("沙丘2", nil)]
        #expect(QualityMatching.hits(hits, matching: "沙丘2", year: "2024").map(\.vodId) == ["沙丘22024", "沙丘 22025", "沙丘2"])
    }
}

@Suite struct HomeShelfTests {
    private func items(_ prefix: String, _ count: Int) -> [DoubanItem] {
        (0..<count).map { DoubanItem(id: "\(prefix)\($0)", title: "\(prefix)\($0)", cover: "", rating: nil, isTV: false) }
    }

    @Test func mixSwapsAboutAThirdForDeeperTitlesWithoutDuplicates() {
        var generator = SystemRandomNumberGenerator()
        let top = items("t", 24)
        // A deeper page can repeat titles already on top; those must not appear twice.
        let mixed = HomeShelf.mix(top: top, deeper: items("d", 24) + Array(top.prefix(5)), using: &generator)
        #expect(mixed.count == 24)
        #expect(Set(mixed.map(\.id)).count == 24)
        #expect(mixed.filter { $0.id.hasPrefix("d") }.count == 8)
        #expect(HomeShelf.mix(top: top, deeper: [], using: &generator).count == 24)
    }

    @Test func extraShelvesHaveUniqueNames() {
        let names = (HomeShelf.core + HomeShelf.extra).map(\.name)
        #expect(Set(names).count == names.count)
    }
}
