using FluentAssertions;
using Otpeek.Core.Windows.Services;
using Xunit;

namespace Otpeek.Core.Tests;

public class FaviconDomainTests
{
    [Theory]
    [InlineData("GitHub", "me@example.com", "github.com", true)]
    [InlineData("pixiv.net", "me", "pixiv.net", true)]
    [InlineData("", "me@company.com", "company.com", true)]
    [InlineData("", "github", "github.com", true)]
    public void Resolves_the_service_the_account_belongs_to(string issuer, string name, string domain, bool confident)
    {
        FaviconService.ResolveInfo(issuer, name).Should().Be((domain, confident));
    }

    [Theory]
    // An unknown issuer only gets a guessed brand logo, never one borrowed from the account name.
    [InlineData("Bank", "apple-hotp", "bank.com")]
    [InlineData("ScreenQR", "screen@example.com", "screenqr.com")]
    [InlineData("MyBank", "me@company.com", "mybank.com")]
    public void An_unknown_issuer_does_not_borrow_the_account_names_logo(string issuer, string name, string guess)
    {
        FaviconService.ResolveInfo(issuer, name).Should().Be((guess, false));
    }

    [Fact]
    public void A_multi_word_unknown_issuer_and_a_personal_mail_address_give_no_icon()
    {
        FaviconService.ResolveInfo("My Local Bank", "me@company.com").Should().BeNull();
        FaviconService.ResolveInfo("", "me@gmail.com").Should().BeNull();
    }
}
