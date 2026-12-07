namespace Uniffi.Otpeek;

/// <summary>
/// Turns errors from the Rust core into sentences for the UI. The generated
/// <see cref="OtpException"/> messages read like "@msg=WebDAV auth failed: 401" or
/// "Exception of type 'Uniffi.Otpeek.OtpException+WrongKey' was thrown.".
/// </summary>
public static class OtpErrorText
{
    public static string Describe(Exception ex) => ex switch
    {
        OtpException.InvalidSecret e => $"The secret key is not valid: {e.msg}",
        OtpException.InvalidUri e => $"The link is not a valid otpauth:// URI: {e.msg}",
        OtpException.InvalidParameter e => e.msg,
        OtpException.WrongPassword => "The password is incorrect.",
        OtpException.WrongKey => "The vault could not be decrypted with this device's key. It belongs to a different vault or the file is damaged.",
        OtpException.Corrupt e => $"The vault file is damaged: {e.msg}",
        OtpException.Io e => $"The vault file could not be read or written: {e.msg}",
        OtpException.Crypto e => $"Encryption failed: {e.msg}",
        OtpException.NotFound => "The account or folder no longer exists.",
        OtpException.NotConfigured => "WebDAV sync is not set up.",
        OtpException.Network e => $"Could not reach the WebDAV server: {e.msg}",
        OtpException.Auth => "The WebDAV server rejected the username or password.",
        OtpException.Conflict => "The vault on the server kept changing during sync. Try again.",
        OtpException.Backend e => e.msg,
        _ => ex.Message,
    };
}
