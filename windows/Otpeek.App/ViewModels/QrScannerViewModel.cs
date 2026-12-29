using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using Otpeek.Core.Services.Interfaces;
using Otpeek.Core.Windows.Services;
using Uniffi.Otpeek;

namespace Otpeek.App.ViewModels;

/// <summary>
/// QR 코드 스캐너 ViewModel.
/// QR에서 원본 URI를 추출한 뒤, 실제 추가는 OtpClient.AddFromUri(otpauth:// 또는
/// otpauth-migration://)로 코어에 위임합니다.
/// </summary>
public partial class QrScannerViewModel : BaseViewModel
{
    private readonly IQrCodeService _qrCodeService;
    private readonly IScreenCaptureService _screenCaptureService;
    private readonly IOtpClientService _client;

    /// <summary>스캔/입력된 원본 URI (otpauth:// 또는 otpauth-migration://)</summary>
    private string? _scannedUri;

    /// <summary>Codes of one Google Authenticator export added while the dialog is open.</summary>
    private readonly HashSet<string> _addedExportUris = new();
    private readonly HashSet<uint> _addedExportNumbers = new();
    private uint _exportTotal;
    private int? _exportId;

    [ObservableProperty]
    private string _statusMessage = "Click 'Scan Screen' to capture QR code from your screen";

    [ObservableProperty]
    private bool _isScanning;

    /// <summary>미리보기용 파싱된 계정 (단일 otpauth:// 인 경우). 마이그레이션 URI면 null.</summary>
    [ObservableProperty]
    private OtpAccount? _scannedAccount;

    [ObservableProperty]
    private bool _hasScannedAccount;

    [ObservableProperty]
    private string? _manualUri;

    public event EventHandler<OtpAccount>? AccountAdded;
    public event EventHandler? CloseRequested;

    public QrScannerViewModel(
        IQrCodeService qrCodeService,
        IScreenCaptureService screenCaptureService,
        IOtpClientService client)
    {
        _qrCodeService = qrCodeService;
        _screenCaptureService = screenCaptureService;
        _client = client;
    }

    [RelayCommand]
    private async Task ScanScreenAsync()
    {
        if (IsScanning) return;

        await ExecuteAsync(async () =>
        {
            IsScanning = true;
            StatusMessage = "Scanning screen for QR codes...";
            ClearPreview();

            var captures = await _screenCaptureService.CaptureAllScreensAsync();

            foreach (var capture in captures)
            {
                if (!capture.IsSuccess) continue;

                var text = _qrCodeService.DecodeFromImage(capture.PixelData, capture.Width, capture.Height);
                if (AcceptScannedText(text))
                    return;
            }

            StatusMessage = "No QR code found on screen. Make the whole QR code visible, or use an image file.";
        });

        IsScanning = false;
    }

    [RelayCommand]
    private void ScanFromFile(string filePath)
    {
        if (string.IsNullOrWhiteSpace(filePath)) return;

        StatusMessage = "Scanning QR code from image file...";
        ClearPreview();

        var text = _qrCodeService.DecodeFromFile(filePath);
        if (!AcceptScannedText(text))
            StatusMessage = "No QR code found in the image file";
    }

    [RelayCommand]
    private void ParseManualUri()
    {
        if (string.IsNullOrWhiteSpace(ManualUri))
        {
            StatusMessage = "Please enter an otpauth:// URI";
            return;
        }

        // Otherwise "Add Account" would still add what was scanned before.
        ClearPreview();
        if (!AcceptScannedText(ManualUri))
            StatusMessage = "Invalid otpauth:// URI format";
    }

    /// <summary>
    /// 스캔/입력된 텍스트가 유효한 OTP URI면 미리보기를 설정하고 true를 반환합니다.
    /// </summary>
    private bool AcceptScannedText(string? text)
    {
        if (string.IsNullOrWhiteSpace(text))
            return false;

        if (text.StartsWith("otpauth-migration://", StringComparison.OrdinalIgnoreCase))
        {
            _scannedUri = text;
            ScannedAccount = null;
            HasScannedAccount = true;
            StatusMessage = OtpeekMethods.ExportQrCode(text) is { total: > 1 } code
                ? $"Google Authenticator export detected: QR code {code.number} of {code.total}, {Accounts(code.accounts)}."
                : "Google Authenticator export detected. It may contain multiple accounts.";
            return true;
        }

        if (text.StartsWith("otpauth://", StringComparison.OrdinalIgnoreCase))
        {
            try
            {
                var preview = OtpeekMethods.ParseOtpauthUri(text, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
                _scannedUri = text;
                ScannedAccount = preview;
                HasScannedAccount = true;
                StatusMessage = "QR code scanned successfully!";
                return true;
            }
            catch (OtpException)
            {
                return false;
            }
        }

        return false;
    }

    private void ClearPreview()
    {
        ScannedAccount = null;
        HasScannedAccount = false;
        _scannedUri = null;
    }

    /// <summary>
    /// True once the scanned accounts are in the vault. The dialog stays open until then:
    /// the user may delete the original after it closes.
    /// </summary>
    public bool IsSaved { get; private set; }

    /// <summary>
    /// True when the saved QR code was one of several. The dialog stays open for the next one:
    /// closing it would leave the other accounts behind.
    /// </summary>
    public bool HasMoreCodes { get; private set; }

    private static string Accounts(uint count) => count == 1 ? "1 account" : $"{count} accounts";

    /// <summary>Call after the URI was added. Returns what is still missing, or null.</summary>
    private string? RecordExportCode(string uri)
    {
        if (OtpeekMethods.ExportQrCode(uri) is not { total: > 1 } code) return null;

        // A code from another export starts a new count.
        if (code.exportId != _exportId || code.total != _exportTotal || _addedExportNumbers.Contains(code.number))
            _addedExportNumbers.Clear();
        _exportId = code.exportId;
        _exportTotal = code.total;
        _addedExportUris.Add(uri);
        _addedExportNumbers.Add(code.number);

        var left = _exportTotal - (uint)_addedExportNumbers.Count;
        if (left == 0) return null;
        return $"Added {Accounts(code.accounts)} from QR code {code.number} of {code.total}. " +
            (left == 1 ? "1 more code has the rest of your accounts." : $"{left} more codes have the rest of your accounts.");
    }

    [RelayCommand]
    private async Task SaveAccountAsync()
    {
        IsSaved = false;
        HasMoreCodes = false;
        if (string.IsNullOrEmpty(_scannedUri)) return;

        // The vault skips accounts it already has, but the user should hear that nothing was new.
        if (_addedExportUris.Contains(_scannedUri))
        {
            StatusMessage = "This QR code was already added. Go to the next code in Google Authenticator.";
            return;
        }

        await ExecuteAsync(() =>
        {
            var added = _client.AddFromUri(_scannedUri!);
            if (added.Count > 0)
            {
                IsSaved = true;
                AccountAdded?.Invoke(this, added[0]);
                StatusMessage = added.Count == 1
                    ? "Account added successfully!"
                    : $"{added.Count} accounts added successfully!";
            }
            return Task.CompletedTask;
        });

        if (!IsSaved)
        {
            StatusMessage = ErrorMessage == null
                ? "Nothing was added: the QR code has no accounts."
                : $"Nothing was added: {ErrorMessage}";
            return;
        }

        if (RecordExportCode(_scannedUri) is { } more)
        {
            HasMoreCodes = true;
            ClearPreview();
            StatusMessage = more;
            return;
        }

        await Task.Delay(1000);
        CloseRequested?.Invoke(this, EventArgs.Empty);
    }

    [RelayCommand]
    private void Cancel()
    {
        CloseRequested?.Invoke(this, EventArgs.Empty);
    }

    public void Reset()
    {
        StatusMessage = "Click 'Scan Screen' to capture QR code from your screen";
        ClearPreview();
        ManualUri = null;
        IsScanning = false;
        HasMoreCodes = false;
        _addedExportUris.Clear();
        _addedExportNumbers.Clear();
    }
}
