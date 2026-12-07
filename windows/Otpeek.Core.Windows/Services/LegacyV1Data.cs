using System.Text.Json;
using Uniffi.Otpeek;
using OtpHashAlgorithm = Uniffi.Otpeek.HashAlgorithm;

namespace Otpeek.Core.Windows.Services;

/// <summary>A v1 folder, ready to add to the vault, with the v1 id its accounts point at.</summary>
public sealed record LegacyFolder(Guid V1Id, OtpFolder Folder);

/// <summary>A v1 account, ready to add once its v1 folder has a vault id.</summary>
public sealed record LegacyAccount(Guid? V1FolderId, OtpAccount Account);

/// <summary>
/// What a v1 profile turns into. <c>Skipped</c> counts accounts whose secret was missing;
/// <c>FoldersUnreadable</c> is set when folders.dat was there but could not be parsed.
/// </summary>
public sealed record LegacyV1Plan(
    IReadOnlyList<LegacyFolder> Folders, IReadOnlyList<LegacyAccount> Accounts, int Skipped,
    bool FoldersUnreadable = false);

/// <summary>
/// Turns the decrypted JSON of the v1 Windows app (OtpAuthenticator) into vault records.
/// No DPAPI or PasswordVault here, so it runs in the cross-platform unit tests.
/// v1 serialized enums as integers: Type Totp=0/Hotp=1, Algorithm Sha1=0/Sha256=1/Sha512=2.
/// Records keep their v1 GUID as id, so migrating twice, or on two PCs that later sync,
/// gives the same ids instead of duplicates.
/// </summary>
public static class LegacyV1Data
{
    public static LegacyV1Plan Plan(string accountsJson, string? foldersJson, Func<Guid, string?> secretFor)
    {
        var v1Accounts = JsonSerializer.Deserialize<List<V1Account>>(accountsJson) ?? new();
        var v1Folders = new List<V1Folder>();
        bool foldersUnreadable = false;
        if (!string.IsNullOrEmpty(foldersJson))
        {
            try { v1Folders = JsonSerializer.Deserialize<List<V1Folder>>(foldersJson) ?? new(); }
            catch (JsonException) { foldersUnreadable = true; } // accounts still migrate
        }

        var folders = v1Folders
            .Where(f => !string.IsNullOrWhiteSpace(f.Name))
            .GroupBy(f => f.Id)
            .Select(g => g.First())
            .Select(f => new LegacyFolder(f.Id,
                OtpAccountExtensions.NewFolder(f.Name.Trim(), color: f.Color) with
                {
                    id = f.Id.ToString(),
                    sortOrder = f.SortOrder,
                    createdAt = ToMs(f.CreatedAt)
                }))
            .ToList();
        var known = folders.Select(f => f.V1Id).ToHashSet();

        var accounts = new List<LegacyAccount>();
        int skipped = 0;
        foreach (var a in v1Accounts)
        {
            string? secret = secretFor(a.Id);
            if (string.IsNullOrWhiteSpace(secret))
            {
                skipped++; // no secret, no codes
                continue;
            }

            var account = OtpAccountExtensions.NewAccount(
                secret: secret,
                type: a.Type == 1 ? OtpType.Hotp : OtpType.Totp,
                issuer: a.Issuer,
                accountName: string.IsNullOrEmpty(a.AccountName) ? a.Issuer : a.AccountName,
                algorithm: a.Algorithm switch
                {
                    1 => OtpHashAlgorithm.Sha256,
                    2 => OtpHashAlgorithm.Sha512,
                    _ => OtpHashAlgorithm.Sha1
                },
                digits: (uint)(a.Digits <= 0 ? 6 : a.Digits),
                period: (uint)(a.Period <= 0 ? 30 : a.Period),
                counter: (ulong)(a.Counter < 0 ? 0 : a.Counter))
                with
            {
                id = a.Id.ToString(),
                isFavorite = a.IsFavorite,
                sortOrder = a.SortOrder,
                color = a.Color,
                // v1 IconPath was a local file path or image data; v2 icon means something else.
                createdAt = ToMs(a.CreatedAt)
            };
            var folderId = a.FolderId is Guid id && known.Contains(id) ? id : (Guid?)null;
            accounts.Add(new LegacyAccount(folderId, account));
        }

        return new LegacyV1Plan(folders, accounts, skipped, foldersUnreadable);
    }

    // 0 lets the core stamp the migration time.
    private static long ToMs(DateTime? t) =>
        t is DateTime d && d.Year > 1970
            ? new DateTimeOffset(DateTime.SpecifyKind(d, d.Kind == DateTimeKind.Unspecified ? DateTimeKind.Utc : d.Kind)).ToUnixTimeMilliseconds()
            : 0;

    private sealed class V1Account
    {
        public Guid Id { get; set; }
        public string Issuer { get; set; } = string.Empty;
        public string AccountName { get; set; } = string.Empty;
        public int Type { get; set; }
        public int Algorithm { get; set; }
        public int Digits { get; set; }
        public int Period { get; set; }
        public long Counter { get; set; }
        public string? IconPath { get; set; }
        public string? Color { get; set; }
        public int SortOrder { get; set; }
        public bool IsFavorite { get; set; }
        public DateTime? CreatedAt { get; set; }
        public Guid? FolderId { get; set; }
    }

    // v1 folders also carried a Segoe glyph icon, which means nothing to other platforms.
    private sealed class V1Folder
    {
        public Guid Id { get; set; }
        public string Name { get; set; } = string.Empty;
        public string? Color { get; set; }
        public int SortOrder { get; set; }
        public DateTime? CreatedAt { get; set; }
    }
}
