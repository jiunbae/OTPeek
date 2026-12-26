using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace Otpeek.App.Views;

/// <summary>
/// Tells Narrator and other screen readers about results that are otherwise only visible.
/// </summary>
internal static class ScreenReader
{
    /// <summary>Reads out a message without moving the focus.</summary>
    public static void Announce(UIElement source, string message)
    {
        if (string.IsNullOrEmpty(message)) return;

        var peer = FrameworkElementAutomationPeer.FromElement(source)
                   ?? FrameworkElementAutomationPeer.CreatePeerForElement(source);
        peer?.RaiseNotificationEvent(
            AutomationNotificationKind.Other,
            AutomationNotificationProcessing.ImportantMostRecent,
            message,
            "OTPeekStatus");
    }

    /// <summary>Shows an error text that starts out collapsed, and reads it out.</summary>
    public static void ShowError(TextBlock errorText)
    {
        errorText.Visibility = Visibility.Visible;
        Announce(errorText, errorText.Text);
    }
}
