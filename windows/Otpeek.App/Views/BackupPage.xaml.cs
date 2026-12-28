using Microsoft.Extensions.DependencyInjection;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Otpeek.Core.Windows.Services;
using Windows.Storage.Pickers;
using Uniffi.Otpeek;

namespace Otpeek.App.Views;

/// <summary>
/// 백업/복원 페이지. 백업 암복호화는 Rust 코어(v2 컨테이너)가 담당하며,
/// 레거시 v1 .otpbackup 가져오기도 코어의 ImportBackupV1로 처리합니다.
/// </summary>
public sealed partial class BackupPage : Page
{
    private readonly IOtpClientService _client;

    public BackupPage()
    {
        this.InitializeComponent();
        _client = App.Services.GetRequiredService<IOtpClientService>();

        ExportButton.Click += OnExportClick;
        ImportButton.Click += OnImportClick;
    }

    private async void OnExportClick(object sender, RoutedEventArgs e)
    {
        var password = await ShowNewPasswordDialogAsync();

        if (string.IsNullOrEmpty(password))
            return;

        var savePicker = new FileSavePicker();
        savePicker.SuggestedStartLocation = PickerLocationId.DocumentsLibrary;
        savePicker.FileTypeChoices.Add("OTP Vault Backup", new[] { ".otpvault" });
        savePicker.SuggestedFileName = $"otpeek_backup_{DateTime.Now:yyyyMMdd}";

        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(App.MainWindow);
        WinRT.Interop.InitializeWithWindow.Initialize(savePicker, hwnd);

        var file = await savePicker.PickSaveFileAsync();
        if (file == null) return;

        try
        {
            byte[] blob = _client.ExportBackup(password);
            await BackupFileWriter.WriteAsync(file.Path, blob);
            await ShowMessageAsync("Success", "Backup exported successfully.");
        }
        catch (Exception ex)
        {
            await ShowMessageAsync("Error", $"Failed to export backup: {OtpErrorText.Describe(ex)}");
        }
    }

    private async void OnImportClick(object sender, RoutedEventArgs e)
    {
        var openPicker = new FileOpenPicker();
        openPicker.SuggestedStartLocation = PickerLocationId.DocumentsLibrary;
        openPicker.FileTypeFilter.Add(".otpvault");
        openPicker.FileTypeFilter.Add(".otpbackup");

        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(App.MainWindow);
        WinRT.Interop.InitializeWithWindow.Initialize(openPicker, hwnd);

        var file = await openPicker.PickSingleFileAsync();
        if (file == null) return;

        var password = await ShowPasswordDialogAsync("Enter Backup Password",
            "Enter the password used to encrypt this backup:");

        if (string.IsNullOrEmpty(password))
            return;

        bool merge = MergeImportRadio.IsChecked == true;
        if (!merge && App.IsSyncOn)
        {
            await ShowMessageAsync("Sync is on", App.ReplaceWhileSyncingText);
            return;
        }
        if (!merge && !await ConfirmReplaceAsync())
            return;

        try
        {
            byte[] data = await File.ReadAllBytesAsync(file.Path);

            uint count;
            try
            {
                // v2 컨테이너 우선
                count = _client.ImportBackup(data, password, merge);
            }
            catch (OtpException.Corrupt)
            {
                // v2가 아니면 레거시 v1 .otpbackup으로 재시도
                count = _client.ImportBackupV1(data, password, merge);
            }

            ImportInfoBar.Severity = InfoBarSeverity.Success;
            ImportInfoBar.Title = "Import Successful";
            ImportInfoBar.Message = $"Imported {count} account{(count == 1 ? "" : "s")} successfully.";
            ImportInfoBar.IsOpen = true;
        }
        catch (OtpException.WrongPassword)
        {
            ImportInfoBar.Severity = InfoBarSeverity.Error;
            ImportInfoBar.Title = "Invalid Password";
            ImportInfoBar.Message = "The password is incorrect or the backup file is corrupted.";
            ImportInfoBar.IsOpen = true;
        }
        catch (Exception ex)
        {
            ImportInfoBar.Severity = InfoBarSeverity.Error;
            ImportInfoBar.Title = "Import Failed";
            ImportInfoBar.Message = OtpErrorText.Describe(ex);
            ImportInfoBar.IsOpen = true;
        }
    }

    private async Task<bool> ConfirmReplaceAsync()
    {
        var dialog = new ContentDialog
        {
            Title = "Replace Current Vault?",
            Content = "This removes current accounts and folders that are not in the backup. This action cannot be undone.",
            PrimaryButtonText = "Replace",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Close,
            XamlRoot = this.XamlRoot
        };

        return await dialog.ShowQueuedAsync() == ContentDialogResult.Primary;
    }

    /// <summary>
    /// Asks for the backup password twice. A typo here would leave a backup nobody can
    /// open, so Export stays disabled until both entries match (the CLI confirms too).
    /// </summary>
    private async Task<string?> ShowNewPasswordDialogAsync()
    {
        var passwordBox = new PasswordBox { Header = "Password" };
        var confirmBox = new PasswordBox { Header = "Confirm password" };
        var mismatchText = new TextBlock
        {
            Text = "Passwords do not match.",
            Foreground = Application.Current.Resources.TryGetValue("SystemFillColorCriticalBrush", out var critical) &&
                         critical is Microsoft.UI.Xaml.Media.Brush criticalBrush
                ? criticalBrush
                : new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Firebrick),
            Visibility = Visibility.Collapsed
        };

        var dialog = new ContentDialog
        {
            Title = "Create Backup Password",
            Content = new StackPanel
            {
                Spacing = 12,
                Children =
                {
                    new TextBlock
                    {
                        Text = "Enter a password to encrypt your backup. You will need it to restore; it cannot be recovered.",
                        TextWrapping = TextWrapping.Wrap
                    },
                    passwordBox,
                    confirmBox,
                    mismatchText
                }
            },
            PrimaryButtonText = "Export",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            IsPrimaryButtonEnabled = false,
            XamlRoot = this.XamlRoot
        };

        void Validate()
        {
            bool filled = passwordBox.Password.Length > 0 && confirmBox.Password.Length > 0;
            bool match = passwordBox.Password == confirmBox.Password;
            dialog.IsPrimaryButtonEnabled = filled && match;
            mismatchText.Visibility = confirmBox.Password.Length > 0 && !match
                ? Visibility.Visible
                : Visibility.Collapsed;
        }
        passwordBox.PasswordChanged += (_, _) => Validate();
        confirmBox.PasswordChanged += (_, _) => Validate();

        var result = await dialog.ShowQueuedAsync();
        return result == ContentDialogResult.Primary && passwordBox.Password == confirmBox.Password
            ? passwordBox.Password
            : null;
    }

    private async Task<string?> ShowPasswordDialogAsync(string title, string message)
    {
        var passwordBox = new PasswordBox { PlaceholderText = "Password" };

        var dialog = new ContentDialog
        {
            Title = title,
            Content = new StackPanel
            {
                Spacing = 12,
                Children =
                {
                    new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap },
                    passwordBox
                }
            },
            PrimaryButtonText = "OK",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = this.XamlRoot
        };

        var result = await dialog.ShowQueuedAsync();

        if (result == ContentDialogResult.Primary)
            return passwordBox.Password;

        return null;
    }

    private async Task ShowMessageAsync(string title, string message)
    {
        var dialog = new ContentDialog
        {
            Title = title,
            Content = message,
            CloseButtonText = "OK",
            XamlRoot = this.XamlRoot
        };

        await dialog.ShowQueuedAsync();
    }
}
