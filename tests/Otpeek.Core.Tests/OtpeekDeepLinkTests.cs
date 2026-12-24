using FluentAssertions;
using Otpeek.Core.Services;
using Xunit;

namespace Otpeek.Core.Tests;

public class OtpeekDeepLinkTests
{
    [Theory]
    [InlineData("otpeek://totp/Example:me?secret=JBSWY3DPEHPK3PXP",
        "otpauth://totp/Example:me?secret=JBSWY3DPEHPK3PXP")]
    [InlineData("otpeek://hotp/me?secret=JBSWY3DPEHPK3PXP&counter=1",
        "otpauth://hotp/me?secret=JBSWY3DPEHPK3PXP&counter=1")]
    [InlineData("otpeek://add?uri=otpauth%3A%2F%2Ftotp%2Fme%3Fsecret%3DJBSWY3DPEHPK3PXP",
        "otpauth://totp/me?secret=JBSWY3DPEHPK3PXP")]
    [InlineData("otpeek://add?uri=otpauth-migration%3A%2F%2Foffline%3Fdata%3DAA", null)]
    [InlineData("otpeek://add?uri=https%3A%2F%2Fexample.com", null)]
    [InlineData("otpeek://add?uri=", null)]
    [InlineData("otpeek://add", null)]
    [InlineData("otpeek://open", null)]
    [InlineData("https://totp/me?secret=JBSWY3DPEHPK3PXP", null)]
    public void ReadsOnlyASingleOtpAuthAccount(string link, string? expected) =>
        OtpeekDeepLink.ToOtpAuthUri(new Uri(link)).Should().Be(expected);
}
