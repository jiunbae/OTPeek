using Microsoft.UI.Xaml.Controls;

namespace Otpeek.App;

/// <summary>
/// WinUI allows one open ContentDialog per thread; a second ShowAsync throws
/// "Only a single ContentDialog can be open at any time", and from an async void
/// handler that ends the process. Dialogs come from several places that do not
/// know about each other (page buttons, file and deep-link activation, sync), so
/// every dialog goes through this queue and waits for the open one to close.
/// A dialog's own button handlers must not show another dialog while it is open:
/// that dialog would wait for its parent, which waits for the handler.
/// </summary>
internal static class DialogQueue
{
    private static readonly SemaphoreSlim Gate = new(1, 1);

    public static async Task<ContentDialogResult> ShowQueuedAsync(this ContentDialog dialog)
    {
        await Gate.WaitAsync();
        try
        {
            return await dialog.ShowAsync();
        }
        finally
        {
            Gate.Release();
        }
    }
}
