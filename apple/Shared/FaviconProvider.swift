import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 앱과 위젯이 공유하는 App Group UserDefaults(파비콘 on/off 등).
public extension UserDefaults {
    static let appGroup = UserDefaults(suiteName: VaultAccess.appGroupId)
}

// 계정 → 도메인 매핑, 그리고 파비콘/로고 이미지의 공유 캐시 + 고화질 다운로드.
// 캐시는 App Group 컨테이너에 두어 앱과 위젯 확장이 같은 이미지를 공유한다.
// 이미지 → 뷰 변환(UIImage/NSImage)은 각 뷰에서 처리하고 여기서는 Data 만 다룬다.

// MARK: - 도메인 해석 + 캐시 경로

public enum FaviconProvider {

    /// 파비콘 캐시 폴더. App Group 을 우선 사용(위젯 공유), 없으면 앱 캐시로 폴백.
    public static let cacheDirectory: URL = {
        let fm = FileManager.default
        let base: URL
        if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: VaultAccess.appGroupId) {
            base = group.appendingPathComponent("Favicons", isDirectory: true)
        } else {
            base = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Favicons", isDirectory: true)
        }
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    static func fileURL(for domain: String) -> URL {
        cacheDirectory.appendingPathComponent(domain.replacingOccurrences(of: "/", with: "_") + ".png")
    }

    /// 디스크에 이미 캐시된 이미지(동기). 위젯 타임라인에서 사용.
    /// 예전 빌드가 원본(최대 1024px)으로 저장한 파일은 읽을 때 한 번 줄여서 다시 저장한다.
    public static func cachedData(for domain: String) -> Data? {
        let url = fileURL(for: domain)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        guard pixelDimension(data) > storedMaxPixel, let small = downscaled(data, maxPixel: storedMaxPixel) else { return data }
        try? small.write(to: url, options: .atomic)
        return small
    }

    // MARK: - 크기 제한

    /// 디스크에 저장하는 아이콘의 최대 변(px). 아이콘은 최대 44pt(@3x 132px)로만 그려지므로
    /// 원본(1024px 로고 등)을 그대로 두면 앱은 매번 큰 이미지를 디코딩하고, 위젯은 이미지 면적
    /// 한도(imageTooLarge)에 걸려 타임라인 저장이 통째로 실패한다.
    static let storedMaxPixel = 256

    /// 긴 변이 maxPixel 이하가 되도록 줄인 PNG. 읽을 수 없는 데이터면 nil.
    public static func downscaled(_ data: Data?, maxPixel: Int) -> Data? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// 인코딩된 이미지의 최대 픽셀 변(멀티 해상도 .ico 포함)을 ImageIO 로 확인한다.
    /// 전체 디코드 없이 헤더만 읽으므로 가볍다.
    static func pixelDimension(_ data: Data) -> Int {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return 0 }
        var maxDim = 0
        for i in 0..<max(CGImageSourceGetCount(src), 1) {
            guard let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
            else { continue }
            let w = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
            let h = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
            maxDim = max(maxDim, w, h)
        }
        return maxDim
    }

    /// 파비콘 표시 on/off. 앱·위젯이 공유하도록 App Group 저장소에 둔다(미설정 시 기본 on).
    public static var faviconsEnabled: Bool {
        (UserDefaults.appGroup?.object(forKey: "showFavicons") as? Bool) ?? true
    }

    // MARK: - 실패 캐시

    /// 로고가 없다고 확인된 도메인(모든 소스가 응답했지만 쓸 이미지가 없음)은 이 기간 동안 다시 받지 않는다. 기록이 없으면 위젯이 갱신될
    /// 때마다(30~60분) 같은 소스들에 다시 요청해 네트워크를 깨우고 타임라인 완성을 늦춘다.
    static let missRetryInterval: TimeInterval = 3 * 24 * 60 * 60
    private static let missesKey = "faviconMisses"

    /// 추측 도메인(brandOnly)과 확신 도메인의 실패는 따로 기록한다.
    private static func missKey(_ domain: String, brandOnly: Bool) -> String {
        brandOnly ? "brand:" + domain : domain
    }

    static func recentlyMissed(_ domain: String, brandOnly: Bool, now: Date = Date()) -> Bool {
        let misses = UserDefaults.appGroup?.dictionary(forKey: missesKey) as? [String: Double]
        guard let at = misses?[missKey(domain, brandOnly: brandOnly)] else { return false }
        return now.timeIntervalSince1970 - at < missRetryInterval
    }

    static func recordMiss(_ domain: String, brandOnly: Bool, now: Date = Date()) {
        guard let defaults = UserDefaults.appGroup else { return }
        var misses = defaults.dictionary(forKey: missesKey) as? [String: Double] ?? [:]
        misses[missKey(domain, brandOnly: brandOnly)] = now.timeIntervalSince1970
        defaults.set(misses, forKey: missesKey)
    }

    /// 계정에 대해 캐시된 파비콘(설정 on + 도메인 해석 + 디스크 캐시가 있을 때).
    public static func cachedData(for account: OtpAccount) -> Data? {
        guard faviconsEnabled, let domain = domain(for: account) else { return nil }
        return cachedData(for: domain)
    }

    /// 계정을 가장 그럴듯한 웹사이트 도메인으로 매핑(로고/파비콘 조회용).
    public static func domain(for account: OtpAccount) -> String? {
        resolve(for: account)?.domain
    }

    /// 도메인과 "확신 여부"를 함께 반환한다.
    /// - confident=true: Known 매핑 / 도메인처럼 생긴 문자열 / 이메일 호스트 → 신뢰. Google·icon.horse
    ///   같은 '항상 무언가 반환하는' 폴백을 써도 대체로 맞다.
    /// - confident=false: 단순 추측(`{issuer}.com`) → 받지 않고 이니셜로 남긴다(엉뚱한 글로브/글자
    ///   로고를 확신처럼 보여주지 않기 위함). 예전에는 실제 브랜드 로고만 주는 Clearbit 을 조회했지만
    ///   서비스가 종료됐다(도메인이 해석되지 않음).
    public static func resolve(for account: OtpAccount) -> (domain: String, confident: Bool)? {
        let issuer = (account.issuer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = account.accountName
        // The issuer names the service. Only without one does the account name stand in:
        // an unknown issuer such as "MyBank" with "me@company.com" or "apple-fan" must not
        // borrow the employer's or Apple's logo. (Same rule as Windows FaviconService.)
        for source in issuer.isEmpty ? [name] : [issuer] {
            let lower = source.lowercased()
            guard !lower.isEmpty else { continue }
            for (key, dom) in known where lower.contains(key) { return (dom, true) }
            // 이미 도메인처럼 보이는 경우("pixiv.net").
            if !lower.contains(" "), lower.contains("."), !lower.contains("@") { return (lower, true) }
            // 이메일 계정명 → 일반 메일 호스트가 아니면 그 도메인 사용.
            if let at = lower.firstIndex(of: "@") {
                let host = String(lower[lower.index(after: at)...])
                if !genericMailHosts.contains(host) { return (host, true) }
            }
        }
        // 마지막 폴백은 issuer 가 '한 단어'일 때만 추측한다(다단어는 사내 툴 등 오매칭이 잦다).
        let words = issuer.lowercased().split(separator: " ")
        if words.count == 1, let first = words.first, !first.isEmpty {
            return ("\(first).com", false)
        }
        return nil
    }

    /// 표시 이름이 도메인으로 깔끔히 매핑되지 않는 알려진 서비스.
    /// 부분일치(contains)이므로 **더 구체적인 키를 먼저** 두어야 한다(순서 있는 배열).
    /// 예: "Amazon Web Services" 는 "amazon" 도 포함하므로 "amazon web services"/"aws" 를
    /// 먼저 검사해야 AWS 로고가 결정적으로 선택된다(Dictionary 는 순서가 불명확해 부적합).
    private static let known: [(String, String)] = [
        ("amazon web services", "aws.amazon.com"),
        ("aws", "aws.amazon.com"),
        ("visit japan web", "vjw-lp.digital.go.jp"),
        ("electronic arts", "ea.com"),
        ("google", "google.com"), ("github", "github.com"), ("gitlab", "gitlab.com"),
        ("amazon", "amazon.com"),
        ("cloudflare", "cloudflare.com"), ("discord", "discord.com"),
        ("facebook", "facebook.com"), ("twitter", "x.com"), ("linkedin", "linkedin.com"),
        ("notion", "notion.so"), ("bitwarden", "bitwarden.com"), ("tumblr", "tumblr.com"),
        ("pixiv", "pixiv.net"), ("nvidia", "nvidia.com"), ("mathworks", "mathworks.com"),
        ("mailgun", "mailgun.com"), ("proxmox", "proxmox.com"),
        ("plaync", "plaync.com"), ("bithumb", "bithumb.com"), ("coinrail", "coinrail.co.kr"),
        ("coinnest", "coinnest.co.kr"), ("coinlink", "coinlink.co.kr"),
        ("miningpoolhub", "miningpoolhub.com"), ("pypi", "pypi.org"),
        ("microsoft", "microsoft.com"), ("apple", "apple.com"),
        ("dropbox", "dropbox.com"), ("slack", "slack.com"),
        ("steam", "steampowered.com"), ("reddit", "reddit.com"),
        ("paypal", "paypal.com"), ("instagram", "instagram.com"), ("binance", "binance.com"),
        ("coinbase", "coinbase.com"), ("upbit", "upbit.com"),
    ]

    private static let genericMailHosts: Set<String> = [
        "gmail.com", "googlemail.com", "naver.com", "outlook.com", "hotmail.com",
        "yahoo.com", "icloud.com", "me.com", "proton.me", "protonmail.com",
    ]
}

// MARK: - 다운로드 + 캐시 (in-flight 중복 제거)

/// 고화질 로고/파비콘을 받아 App Group 에 캐시한다.
/// 우선순위: (1) icon.horse → (2) Google 파비콘 256/128px. 실패 시 nil.
public actor FaviconStore {
    public static let shared = FaviconStore()

    private var memory: [String: Data] = [:]
    private var inFlight: [String: Task<Data?, Never>] = [:]

    public init() {}

    /// 계정의 파비콘이 캐시에 없으면 받아 둔다(설정 on 일 때만). 위젯 프리페치용.
    public func prefetch(_ account: OtpAccount) async {
        guard FaviconProvider.faviconsEnabled,
              let r = FaviconProvider.resolve(for: account),
              FaviconProvider.cachedData(for: r.domain) == nil else { return }
        _ = await iconData(for: r.domain, brandOnly: !r.confident)
    }

    /// 메모리 → 디스크 → 네트워크 순으로 이미지를 얻는다.
    /// brandOnly=true(추측 도메인)면 받지 않는다(이니셜).
    public func iconData(for domain: String, brandOnly: Bool = false) async -> Data? {
        if let cached = memory[domain] { return cached }
        if let disk = FaviconProvider.cachedData(for: domain) {
            memory[domain] = disk
            return disk
        }
        if let task = inFlight[domain] { return await task.value }
        if FaviconProvider.recentlyMissed(domain, brandOnly: brandOnly) { return nil }

        let task = Task<Data?, Never> {
            let result = await Self.download(domain: domain, brandOnly: brandOnly)
            if result.definitiveMiss { FaviconProvider.recordMiss(domain, brandOnly: brandOnly) }
            return result.data
        }
        inFlight[domain] = task
        let data = await task.value
        inFlight[domain] = nil
        if let original = data {
            let stored = FaviconProvider.downscaled(original, maxPixel: FaviconProvider.storedMaxPixel) ?? original
            memory[domain] = stored
            try? stored.write(to: FaviconProvider.fileURL(for: domain), options: .atomic)
            return stored
        }
        return data
    }

    /// 소스들을 화질 우선순위로 시도한다.
    /// (1) icon.horse — 대개 512px PNG.
    /// (2) Google s2 256/128 — 항상 무언가 반환하는 안정적 폴백.
    /// (Clearbit 로고 API 는 서비스가 종료돼 도메인이 해석되지 않으므로 뺐다.)
    /// 받은 이미지가 이미 충분히 크면(≥128px) 즉시 사용하고, 모두 작을 때만
    /// 그중 가장 큰 것을 쓴다(16px 짜리 저화질 파비콘을 피한다).
    /// SVG/HTML 등 래스터가 아닌 응답(UIImage/NSImage 로 못 읽음)은 건너뛴다.
    /// - Returns: 받은 이미지와, 실패라면 그것이 확실한 실패(모든 소스가 응답은 했지만 쓸 이미지가
    ///   없음)인지 여부. 오프라인·타임아웃 같은 일시 실패는 definitiveMiss=false 라 다음에 다시 시도한다.
    private static func download(domain: String, brandOnly: Bool = false) async -> (data: Data?, definitiveMiss: Bool) {
        // 추측 도메인은 브랜드 로고만 주는 소스가 없어 받지 않는다(이니셜). 일시 실패로 돌려
        // 기록도 남기지 않는다.
        guard !brandOnly else { return (nil, false) }
        let sources = [
            "https://icon.horse/icon/\(domain)",
            "https://www.google.com/s2/favicons?domain=\(domain)&sz=256",
            "https://www.google.com/s2/favicons?domain=\(domain)&sz=128",
        ]
        var best: Data?
        var bestDim = 0
        var transientFailure = false
        for urlString in sources {
            guard let url = URL(string: urlString) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 8
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse else {
                transientFailure = true   // 네트워크 오류·타임아웃·취소
                continue
            }
            if http.statusCode >= 500 || http.statusCode == 429 { transientFailure = true; continue }
            guard http.statusCode == 200 else { continue }
            // 200 인데 이미지가 아니면(캡티브 포털의 로그인 페이지 등) 확실한 실패로 보지 않는다.
            guard data.count > 200, isRasterImage(data) else { transientFailure = true; continue }
            let dim = FaviconProvider.pixelDimension(data)
            if dim >= 128 { return (data, false) }            // 이미 선명 → 채택
            if dim > bestDim { best = data; bestDim = dim }  // 더 큰 후보 기억
        }
        return (best, best == nil && !transientFailure)
    }

    private static func isRasterImage(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let b = [UInt8](data.prefix(12))
        if b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return true }          // PNG
        if b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return true }                        // JPEG
        if b[0] == 0x47, b[1] == 0x49, b[2] == 0x46 { return true }                        // GIF
        if b[0] == 0x42, b[1] == 0x4D { return true }                                      // BMP
        if b[0] == 0x00, b[1] == 0x00, b[2] == 0x01, b[3] == 0x00 { return true }          // ICO
        if b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46,
           b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return true }        // WEBP
        return false
    }
}
