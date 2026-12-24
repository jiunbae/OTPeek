using System.Runtime.InteropServices;
using Otpeek.Core.Services.Interfaces;
using Windows.ApplicationModel.DataTransfer;

namespace Otpeek.Core.Windows.Services;

/// <summary>
/// Windows 클립보드 서비스
/// </summary>
public class ClipboardService : IClipboardService
{
    private CancellationTokenSource? _autoClearCts;

    public async Task CopyAsync(string text, int autoClearSeconds = 0)
    {
        CancelAutoClear();

        // 클립보드 히스토리(Win+V)와 기기 간 동기화에서 제외
        var options = new ClipboardContentOptions { IsAllowedInHistory = false, IsRoamable = false };
        for (int attempt = 1; ; attempt++)
        {
            try
            {
                var dataPackage = new DataPackage();
                dataPackage.SetText(text);
                if (Clipboard.SetContentWithOptions(dataPackage, options))
                    break;
            }
            catch (COMException) when (attempt < 5)
            {
                // Another app has the clipboard open.
            }

            if (attempt >= 5)
                throw new InvalidOperationException("The clipboard is in use by another app. Try again.");
            await Task.Delay(30);
        }
        // Read this before the retries below: another app may copy something meanwhile.
        uint sequence = GetClipboardSequenceNumber();
        // The code is on the clipboard already. A failed flush only means that it goes away
        // when the app exits, so it must not stop the code from being cleared later.
        await TryRepeatedlyAsync(Clipboard.Flush);

        if (autoClearSeconds > 0)
        {
            _autoClearCts = new CancellationTokenSource();
            // Not awaited: callers report "Copied" now, not after the code is cleared.
            _ = ClearLaterAsync(text, sequence, autoClearSeconds, _autoClearCts.Token);
        }
    }

    private async Task ClearLaterAsync(string text, uint sequence, int seconds, CancellationToken token)
    {
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(seconds), token);
            // Leave the clipboard alone if the user has copied something else since.
            if (GetClipboardSequenceNumber() == sequence || await GetTextAsync() == text)
                await ClearAsync();
        }
        catch (TaskCanceledException)
        {
        }
    }

    [DllImport("user32.dll")]
    private static extern uint GetClipboardSequenceNumber();

    public Task ClearAsync() => TryRepeatedlyAsync(Clipboard.Clear);

    /// <summary>Another app can hold the clipboard open for a moment.</summary>
    private static async Task TryRepeatedlyAsync(Action action)
    {
        for (int attempt = 1; attempt <= 5; attempt++)
        {
            try
            {
                action();
                return;
            }
            catch (Exception)
            {
                await Task.Delay(30 * attempt);
            }
        }
    }

    public async Task<string?> GetTextAsync()
    {
        try
        {
            var content = Clipboard.GetContent();
            if (content.Contains(StandardDataFormats.Text))
            {
                return await content.GetTextAsync();
            }
        }
        catch
        {
        }

        return null;
    }

    public void CancelAutoClear()
    {
        _autoClearCts?.Cancel();
        _autoClearCts?.Dispose();
        _autoClearCts = null;
    }
}
