using FluentAssertions;
using Uniffi.Otpeek;
using Xunit;

namespace Otpeek.Core.Tests;

/// <summary>
/// Errors from the Rust core reach the UI as sentences, not as "@msg=…" or
/// "Exception of type 'Uniffi.Otpeek.OtpException+WrongKey' was thrown.".
/// </summary>
public class OtpErrorTextTests
{
    [Fact]
    public void Auth_IsASentence()
    {
        OtpErrorText.Describe(new OtpException.Auth("WebDAV auth failed: 401 Unauthorized"))
            .Should().Be("The WebDAV server rejected the username or password.");
    }

    [Fact]
    public void VariantsWithoutFields_DoNotShowTheTypeName()
    {
        Exception[] errors =
        {
            new OtpException.WrongKey(),
            new OtpException.WrongPassword(),
            new OtpException.NotConfigured(),
            new OtpException.Conflict(),
        };
        foreach (var error in errors)
        {
            OtpErrorText.Describe(error).Should().NotContain("Exception of type").And.NotContain("Uniffi");
        }
    }

    [Fact]
    public void Messages_DropTheGeneratedPrefix()
    {
        OtpErrorText.Describe(new OtpException.Network("connection refused"))
            .Should().Be("Could not reach the WebDAV server: connection refused");
        OtpErrorText.Describe(new OtpException.Backend("Enter an HTTPS WebDAV URL."))
            .Should().Be("Enter an HTTPS WebDAV URL.");
        OtpErrorText.Describe(new OtpException.InvalidUri("missing secret"))
            .Should().NotContain("@msg");
    }

    [Fact]
    public void OtherExceptions_KeepTheirMessage()
    {
        OtpErrorText.Describe(new IOException("disk full")).Should().Be("disk full");
    }
}
