using System;

namespace Otpeek.Core.Services;

/// <summary>
/// Reads the account in an otpeek:// link.
///   otpeek://totp/… and otpeek://hotp/…          the same link with the otpauth scheme
///   otpeek://add?uri=&lt;url-encoded otpauth://…&gt;  the wrapped link
/// Any web page can open such a link, so only a single otpauth:// account is accepted.
/// </summary>
public static class OtpeekDeepLink
{
    private const string Scheme = "otpeek://";
    private const string OtpAuth = "otpauth://";

    public static string? ToOtpAuthUri(Uri uri)
    {
        if (!string.Equals(uri.Scheme, "otpeek", StringComparison.OrdinalIgnoreCase))
            return null;

        var host = uri.Host.ToLowerInvariant();
        if (host == "totp" || host == "hotp")
            return OtpAuth + uri.OriginalString.Substring(Scheme.Length);

        if (host != "add")
            return null;

        foreach (var pair in uri.Query.TrimStart('?').Split('&'))
        {
            var parts = pair.Split(new[] { '=' }, 2);
            if (parts.Length != 2 || !parts[0].Equals("uri", StringComparison.OrdinalIgnoreCase))
                continue;

            var inner = Uri.UnescapeDataString(parts[1]);
            return inner.StartsWith(OtpAuth, StringComparison.OrdinalIgnoreCase) ? inner : null;
        }
        return null;
    }
}
