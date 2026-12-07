import AVFoundation
import LibreTVCore
import UniformTypeIdentifiers

/// Serves HLS playlists to AVPlayer after stripping ad groups (LibreTV's `stripAdGroups`).
/// Playlists are requested under the `ltv-http(s)` scheme so they come here; segments, keys and maps
/// are rewritten to absolute URLs and load directly.
final class AdFilteringResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    let queue = DispatchQueue(label: "libretv.hls-playlist-loader")
    private let session: URLSession
    private var tasks: [ObjectIdentifier: URLSessionDataTask] = [:]

    private static let playlistUTI = UTType(mimeType: "application/vnd.apple.mpegurl")?.identifier ?? "public.m3u-playlist"

    override init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.httpAdditionalHeaders = ["User-Agent": HTTPClient.browserUserAgent]
        session = URLSession(configuration: config)
        super.init()
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let wrapped = loadingRequest.request.url, let realURL = HLSProxyScheme.unwrap(wrapped) else { return false }
        let key = ObjectIdentifier(loadingRequest)
        let task = session.dataTask(with: realURL) { [weak self] data, response, error in
            self?.queue.async {
                self?.tasks[key] = nil
                Self.finish(loadingRequest, realURL: realURL, data: data, response: response, error: error)
            }
        }
        tasks[key] = task
        task.resume()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }

    private static func finish(
        _ request: AVAssetResourceLoadingRequest, realURL: URL, data: Data?, response: URLResponse?, error: Error?
    ) {
        guard !request.isCancelled else { return }
        if let error {
            request.finishLoading(with: error)
            return
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            request.finishLoading(with: LibreTVError.httpStatus(http.statusCode))
            return
        }
        guard let data else {
            request.finishLoading(with: LibreTVError.invalidResponse("播放列表为空"))
            return
        }
        var text = String(decoding: data, as: UTF8.self)
        guard text.contains("#EXTM3U") else {
            request.finishLoading(with: LibreTVError.invalidResponse("不是有效的 m3u8 播放列表"))
            return
        }
        let baseURL = response?.url ?? realURL
        if !M3U8Rewriter.isMasterPlaylist(text) {
            text = M3U8AdFilter.stripAdGroups(text)
        }
        let body = Data(M3U8Rewriter.rewrite(text, baseURL: baseURL, wrapPlaylist: HLSProxyScheme.wrap).utf8)
        if let info = request.contentInformationRequest {
            info.contentType = playlistUTI
            info.contentLength = Int64(body.count)
            info.isByteRangeAccessSupported = false
        }
        request.dataRequest?.respond(with: body)
        request.finishLoading()
    }
}
