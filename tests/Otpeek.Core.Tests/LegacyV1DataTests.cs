using FluentAssertions;
using Otpeek.Core.Windows.Services;
using Uniffi.Otpeek;
using Xunit;

namespace Otpeek.Core.Tests;

/// <summary>
/// The v1 Windows profile (OtpAuthenticator accounts.dat + folders.dat) mapped into vault records.
/// JSON below is shaped like v1's System.Text.Json output.
/// </summary>
public class LegacyV1DataTests
{
    private static readonly Guid Work = Guid.Parse("11111111-1111-1111-1111-111111111111");
    private static readonly Guid Gh = Guid.Parse("aaaaaaaa-0000-0000-0000-000000000001");
    private static readonly Guid Hotp = Guid.Parse("aaaaaaaa-0000-0000-0000-000000000002");
    private static readonly Guid NoSecret = Guid.Parse("aaaaaaaa-0000-0000-0000-000000000003");
    private static readonly Guid Orphan = Guid.Parse("aaaaaaaa-0000-0000-0000-000000000004");

    private const string Accounts = """
    [
      {"Id":"aaaaaaaa-0000-0000-0000-000000000001","Issuer":"GitHub","AccountName":"me","Type":0,
       "Algorithm":2,"Digits":8,"Period":60,"Counter":0,"IconPath":"C:\\\\icons\\\\gh.png","Color":"#FF0000",
       "SortOrder":3,"IsFavorite":true,"CreatedAt":"2026-01-02T03:04:05Z","LastUsedAt":null,
       "Notes":"n","FolderId":"11111111-1111-1111-1111-111111111111"},
      {"Id":"aaaaaaaa-0000-0000-0000-000000000002","Issuer":"Bank","AccountName":"","Type":1,
       "Algorithm":0,"Digits":6,"Period":30,"Counter":5,"SortOrder":1,"IsFavorite":false,"FolderId":null},
      {"Id":"aaaaaaaa-0000-0000-0000-000000000003","Issuer":"Lost","AccountName":"x","Type":0,
       "Algorithm":0,"Digits":6,"Period":30,"Counter":0,"SortOrder":0,"IsFavorite":false},
      {"Id":"aaaaaaaa-0000-0000-0000-000000000004","Issuer":"Orphan","AccountName":"y","Type":0,
       "Algorithm":1,"Digits":0,"Period":0,"Counter":0,"SortOrder":0,"IsFavorite":false,
       "FolderId":"99999999-9999-9999-9999-999999999999"}
    ]
    """;

    private const string Folders = """
    [ {"Id":"11111111-1111-1111-1111-111111111111","Name":" Work ","Icon":"","Color":"#0078D4",
       "SortOrder":2,"CreatedAt":"2026-01-02T03:04:05Z"} ]
    """;

    private static string? Secret(Guid id) =>
        id == NoSecret ? null : id == Hotp ? "GEZDGNBVGY3TQOJQ" : "JBSWY3DPEHPK3PXP";

    [Fact]
    public void Plan_MapsAccountsFoldersAndSkipsMissingSecrets()
    {
        var plan = LegacyV1Data.Plan(Accounts, Folders, Secret);

        plan.Skipped.Should().Be(1);
        plan.Folders.Should().ContainSingle();
        plan.Folders[0].V1Id.Should().Be(Work);
        plan.Folders[0].Folder.name.Should().Be("Work");
        plan.Folders[0].Folder.color.Should().Be("#0078D4");
        plan.Folders[0].Folder.sortOrder.Should().Be(2);

        plan.Accounts.Should().HaveCount(3);
        var gh = plan.Accounts[0];
        gh.V1FolderId.Should().Be(Work);
        gh.Account.issuer.Should().Be("GitHub");
        gh.Account.otpType.Should().Be(OtpType.Totp);
        gh.Account.algorithm.Should().Be(HashAlgorithm.Sha512);
        gh.Account.digits.Should().Be(8u);
        gh.Account.period.Should().Be(60u);
        gh.Account.isFavorite.Should().BeTrue();
        gh.Account.sortOrder.Should().Be(3);
        gh.Account.secret.Should().Be("JBSWY3DPEHPK3PXP");
        gh.Account.id.Should().Be(Gh.ToString(), "the v1 id is kept so a second run adds nothing");
        gh.Account.icon.Should().BeNull("v1 IconPath was a local path, not a v2 icon");
        gh.Account.createdAt.Should().Be(DateTimeOffset.Parse("2026-01-02T03:04:05Z").ToUnixTimeMilliseconds());
        plan.Folders[0].Folder.id.Should().Be(Work.ToString());

        var hotp = plan.Accounts[1];
        hotp.V1FolderId.Should().BeNull();
        hotp.Account.otpType.Should().Be(OtpType.Hotp);
        hotp.Account.counter.Should().Be(5ul);
        hotp.Account.accountName.Should().Be("Bank", "an empty v1 name falls back to the issuer");

        var orphan = plan.Accounts[2];
        orphan.V1FolderId.Should().BeNull("its folder is not in folders.dat");
        orphan.Account.algorithm.Should().Be(HashAlgorithm.Sha256);
        orphan.Account.digits.Should().Be(6u);
        orphan.Account.period.Should().Be(30u);
    }

    [Fact]
    public void Plan_WithoutFoldersFile_KeepsAccountsOutOfFolders()
    {
        var plan = LegacyV1Data.Plan(Accounts, null, Secret);

        plan.Folders.Should().BeEmpty();
        plan.Accounts.Should().OnlyContain(a => a.V1FolderId == null);
    }

    [Fact]
    public void Plan_WithUnreadableFolders_StillMapsAccounts()
    {
        var plan = LegacyV1Data.Plan(Accounts, "not json", Secret);

        plan.FoldersUnreadable.Should().BeTrue();
        plan.Folders.Should().BeEmpty();
        plan.Accounts.Should().HaveCount(3);
    }
}
