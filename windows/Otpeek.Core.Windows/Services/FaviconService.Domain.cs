namespace Otpeek.Core.Windows.Services;

/// <summary>
/// Issuer/account name to icon domain. Kept apart from the download code so the
/// cross-platform unit tests can link it; mirrors apple/Shared/FaviconProvider.swift.
/// </summary>
public sealed partial class FaviconService
{
    /// 표시 이름이 도메인으로 깔끔히 매핑되지 않는 알려진 서비스.
    /// 부분일치(Contains)이므로 더 구체적인 키("amazon web services")를 먼저 둔다.
    private static readonly (string Key, string Domain)[] Known =
    {
        ("amazon web services", "aws.amazon.com"),
        ("aws", "aws.amazon.com"),
        ("visit japan web", "vjw-lp.digital.go.jp"),
        ("electronic arts", "ea.com"),
        ("google", "google.com"),
        ("github", "github.com"),
        ("gitlab", "gitlab.com"),
        ("amazon", "amazon.com"),
        ("cloudflare", "cloudflare.com"),
        ("discord", "discord.com"),
        ("facebook", "facebook.com"),
        ("twitter", "x.com"),
        ("linkedin", "linkedin.com"),
        ("notion", "notion.so"),
        ("bitwarden", "bitwarden.com"),
        ("tumblr", "tumblr.com"),
        ("pixiv", "pixiv.net"),
        ("nvidia", "nvidia.com"),
        ("mathworks", "mathworks.com"),
        ("mailgun", "mailgun.com"),
        ("proxmox", "proxmox.com"),
        ("plaync", "plaync.com"),
        ("bithumb", "bithumb.com"),
        ("coinrail", "coinrail.co.kr"),
        ("coinnest", "coinnest.co.kr"),
        ("coinlink", "coinlink.co.kr"),
        ("miningpoolhub", "miningpoolhub.com"),
        ("pypi", "pypi.org"),
        ("microsoft", "microsoft.com"),
        ("apple", "apple.com"),
        ("dropbox", "dropbox.com"),
        ("slack", "slack.com"),
        ("steam", "steampowered.com"),
        ("reddit", "reddit.com"),
        ("paypal", "paypal.com"),
        ("instagram", "instagram.com"),
        ("binance", "binance.com"),
        ("coinbase", "coinbase.com"),
        ("upbit", "upbit.com"),
    };

    private static readonly HashSet<string> GenericMailHosts = new(StringComparer.OrdinalIgnoreCase)
    {
        "gmail.com", "googlemail.com", "naver.com", "outlook.com", "hotmail.com",
        "yahoo.com", "icloud.com", "me.com", "proton.me", "protonmail.com",
    };

    /// <summary>발행처/계정명만으로 도메인만 해석(위젯 캐시 조회 등, 확신여부 불필요).</summary>
    public static string? ResolveDomain(string? issuer, string? accountName)
        => ResolveInfo(issuer, accountName)?.Domain;

    /// <summary>
    /// 도메인 + 확신여부. Confident=true(Known/실도메인/이메일)면 전체 소스, false(단순 추측)면
    /// 브랜드 로고만. 추측은 issuer 가 '한 단어'일 때만(다단어는 오매칭이 잦다).
    /// </summary>
    public static (string Domain, bool Confident)? ResolveInfo(string? issuer, string? accountName)
    {
        issuer = (issuer ?? string.Empty).Trim();
        var name = accountName ?? string.Empty;

        // The issuer names the service. Only without one does the account name stand in:
        // an unknown issuer such as "MyBank" with "me@company.com" or "apple-fan" must not
        // borrow the employer's or Apple's logo.
        foreach (var source in issuer.Length > 0 ? new[] { issuer } : new[] { name })
        {
            var lower = source.ToLowerInvariant();
            if (string.IsNullOrEmpty(lower)) continue;

            foreach (var (key, dom) in Known)
                if (lower.Contains(key)) return (dom, true);

            // 이미 도메인처럼 보이는 경우("pixiv.net").
            if (!lower.Contains(' ') && lower.Contains('.') && !lower.Contains('@'))
                return (lower, true);

            // 이메일 계정명 → 일반 메일 호스트가 아니면 그 도메인 사용.
            var at = lower.IndexOf('@');
            if (at >= 0)
            {
                var host = lower[(at + 1)..];
                if (!GenericMailHosts.Contains(host)) return (host, true);
            }
        }

        var words = issuer.ToLowerInvariant().Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (words.Length == 1) return ($"{words[0]}.com", false);
        return null;
    }

}
