using System.Security.Cryptography;
using System.Text;
using Otpeek.Core.Services.Interfaces;
using Uniffi.Otpeek;

namespace Otpeek.Core.Windows.Services;

/// <summary>
/// How many v1 accounts reached the vault, how many could not (no secret, or one the core
/// rejected), how many folders came along, and whether folders.dat could not be read.
/// </summary>
public sealed record LegacyMigrationResult(int Imported, int Skipped, int Folders, bool FoldersLost = false);

/// <summary>
/// Migrates the local store of the v1 Windows app into the v2 vault.
///
/// v1 was called OtpAuthenticator and kept, under <c>%LOCALAPPDATA%\OtpAuthenticator</c>:
///  - <c>accounts.dat</c>: DPAPI (CurrentUser, no entropy) protected JSON list of accounts;
///  - <c>folders.dat</c>: the same for folders, which accounts reference by <c>FolderId</c>;
///  - each Base32 secret in PasswordVault("OtpAuthenticator", "secret_{id}"), or in the
///    DPAPI fallback file <c>secrets\{base64safe(key)}.dat</c> (entropy = UTF8(key)).
/// The 2.0 rebrand renamed these paths to "Otpeek" by mistake; that location is still
/// checked second. After a migration the files are renamed <c>{name}.migrated</c>.
/// Records keep their v1 ids and ids the vault already has are skipped, so running it
/// again after an interrupted attempt does not duplicate anything.
/// </summary>
public interface ILegacyMigrationService
{
    /// <summary>Whether a v1 profile is waiting to be migrated.</summary>
    bool HasLegacyData();

    /// <summary>
    /// Imports the v1 folders and accounts into the open vault and renames the v1 files.
    /// Throws <see cref="InvalidDataException"/> and leaves the files in place when the
    /// account list cannot be decrypted (for example under a different Windows user).
    /// </summary>
    LegacyMigrationResult Migrate(IOtpClientService client);
}

public sealed class LegacyMigrationService : ILegacyMigrationService
{
    private const string SecretsPrefix = "secret_";

    private readonly ISecureStorageService _secureStorage;

    public LegacyMigrationService(ISecureStorageService secureStorage)
    {
        _secureStorage = secureStorage;
    }

    private sealed record Location(string Dir, string Resource);

    private IEnumerable<Location> Locations()
    {
        string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        yield return new Location(Path.Combine(localAppData, "OtpAuthenticator"), "OtpAuthenticator");
        yield return new Location(_secureStorage.DataDirectory, "Otpeek");
    }

    private static IEnumerable<string> AccountFiles(Location l)
    {
        yield return Path.Combine(l.Dir, "accounts.dat");
        yield return Path.Combine(l.Dir, "accounts.json");
    }

    private (Location Location, string File)? Find() =>
        Locations()
            .SelectMany(l => AccountFiles(l).Select(f => (Location: l, File: f)))
            .Where(x => File.Exists(x.File))
            .Select(x => ((Location, string)?)x)
            .FirstOrDefault();

    public bool HasLegacyData() => Find() != null;

    public LegacyMigrationResult Migrate(IOtpClientService client)
    {
        var found = Find();
        if (found == null)
            return new LegacyMigrationResult(0, 0, 0);
        var (location, accountsFile) = found.Value;

        string accountsJson;
        try
        {
            accountsJson = Unprotect(accountsFile, null);
        }
        catch (Exception ex)
        {
            throw new InvalidDataException(
                $"The accounts from the previous version could not be read, so nothing was migrated. " +
                $"The file was left at {accountsFile}; OTPeek tries again at each start until it is " +
                $"migrated or moved away. ({ex.Message})", ex);
        }

        string foldersFile = Path.Combine(location.Dir, "folders.dat");
        string? foldersJson = null;
        bool foldersLost = false;
        if (File.Exists(foldersFile))
        {
            try { foldersJson = Unprotect(foldersFile, null); }
            catch { foldersLost = true; } // accounts still migrate, just without folders
        }

        LegacyV1Plan plan;
        try
        {
            plan = LegacyV1Data.Plan(accountsJson, foldersJson, id => LoadSecretKey(location, id));
        }
        catch (Exception ex) when (ex is System.Text.Json.JsonException or NotSupportedException)
        {
            throw new InvalidDataException(
                $"The accounts from the previous version are not in the expected format, so nothing " +
                $"was migrated. The file was left at {accountsFile}; OTPeek tries again at each start " +
                $"until it is migrated or moved away.", ex);
        }

        var folderIds = client.ListFolders().Select(f => f.id).ToHashSet();
        int folders = 0;
        foreach (var folder in plan.Folders)
        {
            if (folderIds.Add(folder.Folder.id))
            {
                client.AddFolder(folder.Folder);
                folders++;
            }
        }

        var accountIds = client.ListAccounts().Select(a => a.id).ToHashSet();
        int imported = 0, skipped = plan.Skipped;
        foreach (var account in plan.Accounts)
        {
            if (!accountIds.Add(account.Account.id))
                continue; // an earlier, interrupted run already brought it
            string? folderId = account.V1FolderId?.ToString();
            try
            {
                client.AddAccount(account.Account with
                {
                    folderId = folderId != null && folderIds.Contains(folderId) ? folderId : null
                });
                imported++;
            }
            catch (OtpException.InvalidSecret)
            {
                skipped++; // one bad secret must not stop the rest
            }
        }

        RenameLegacy(accountsFile);
        if (foldersJson != null)
            RenameLegacy(foldersFile);
        return new LegacyMigrationResult(imported, skipped, folders, foldersLost || plan.FoldersUnreadable);
    }

    private static string Unprotect(string path, byte[]? entropy)
    {
        byte[] plain = ProtectedData.Unprotect(File.ReadAllBytes(path), entropy, DataProtectionScope.CurrentUser);
        return Encoding.UTF8.GetString(plain);
    }

    private static string? LoadSecretKey(Location location, Guid accountId)
    {
        string key = $"{SecretsPrefix}{accountId}";
        try
        {
            var vault = new global::Windows.Security.Credentials.PasswordVault();
            var credential = vault.Retrieve(location.Resource, key);
            credential.RetrievePassword();
            return credential.Password;
        }
        catch
        {
            try
            {
                string safeKey = Convert.ToBase64String(Encoding.UTF8.GetBytes(key))
                    .Replace('/', '_')
                    .Replace('+', '-');
                string filePath = Path.Combine(location.Dir, "secrets", $"{safeKey}.dat");
                return File.Exists(filePath) ? Unprotect(filePath, Encoding.UTF8.GetBytes(key)) : null;
            }
            catch
            {
                return null;
            }
        }
    }

    private static void RenameLegacy(string legacyFile)
    {
        try
        {
            string target = legacyFile + ".migrated";
            if (File.Exists(target))
                File.Delete(target);
            File.Move(legacyFile, target);
        }
        catch
        {
            // Not fatal: the vault exists now, so the next launch does not migrate again.
        }
    }
}
