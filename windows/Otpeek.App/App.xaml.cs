using Microsoft.Extensions.DependencyInjection;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Otpeek.App.ViewModels;
using Otpeek.App.Views;
using Otpeek.Core.Extensions;
using Otpeek.Core.Models;
using Otpeek.Core.Services;
using Otpeek.Core.Windows.Extensions;
using Otpeek.Core.Windows.Services;
using Otpeek.Core.Services.Interfaces;
using H.NotifyIcon;
using Microsoft.Windows.AppLifecycle;
using Uniffi.Otpeek;
using System.Linq;

namespace Otpeek.App;

/// <summary>
/// 애플리케이션 엔트리포인트
/// </summary>
public partial class App : Application
{
    private const int MaxTrayOtpItems = 10;
    private const int TrayContextMenuNameMaxLength = 18;
    private TaskbarIcon? _trayIcon;
    private TrayPopupWindow? _trayPopupWindow;
    private MenuFlyout? _trayContextMenu;
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? _autoSyncTimer;
    private bool _autoSyncRunning;

    /// <summary>
    /// 파일 연결(.otpvault)로 앱이 활성화될 때 열린 파일 경로.
    /// 잠금 해제 흐름이 끝난 뒤 가져오기/복원 다이얼로그에서 소비됩니다.
    /// </summary>
    private string? _pendingImportPath;
    private string? _pendingAddUri;

    public static IServiceProvider Services { get; private set; } = null!;

    /// <summary>
    /// 메인 윈도우 접근용 정적 속성
    /// </summary>
    public static Window? MainWindow { get; private set; }

    public App()
    {
        UnhandledException += (_, eventArgs) =>
            LogStartup("WinUI unhandled exception", eventArgs.Exception);

        try
        {
            this.InitializeComponent();

            // DI 컨테이너 설정
            Services = ConfigureServices();
        }
        catch (Exception ex)
        {
            LogStartup("App construction failed", ex);
            throw;
        }
    }

    protected override async void OnLaunched(LaunchActivatedEventArgs args)
    {
        // 파일 연결(.otpvault) 등 확장 활성화 인자 확보
        var activationArgs = AppInstance.GetCurrent().GetActivatedEventArgs();

        // 단일 인스턴스: 이미 실행 중인 인스턴스가 있으면 이 활성화를 그쪽으로 넘기고 종료.
        // (실행 중 파일을 더블클릭해도 두 번째 인스턴스가 뜨지 않고 기존 창이 처리)
        var mainInstance = AppInstance.FindOrRegisterForKey("OtpeekMainInstance");
        if (!mainInstance.IsCurrent)
        {
            await mainInstance.RedirectActivationToAsync(activationArgs);
            Environment.Exit(0);
            return;
        }

        // 실행 중 추가 활성화(파일 재연결)를 처리하기 위한 이벤트 구독
        mainInstance.Activated += OnAppInstanceActivated;

        // 이번 실행에서 열린 파일 경로 보관
        CapturePendingFile(activationArgs);

        // 설정 로드
        var settingsService = Services.GetRequiredService<ISettingsService>();
        await settingsService.LoadAsync();

        // 메인 윈도우 생성
        MainWindow = new MainWindow();

        // 저장된 테마 적용
        SettingsViewModel.ApplyTheme(settingsService.Settings.Theme);

        // 시스템 트레이 초기화
        InitializeTrayIcon();

        // 윈도우를 먼저 활성화하여 다이얼로그를 표시할 XamlRoot를 확보
        MainWindow.Activate();

        // 볼트 잠금 해제 / 최초 실행 / 마이그레이션 흐름
        // (최초 실행 + 파일 활성화 시 "이 백업으로 복원" 옵션을 제공)
        await UnlockVaultAsync();

        // WebDAV 동기화 백엔드 구성 (설정에 활성화되어 있으면)
        ConfigureSyncFromSettings(settingsService);
        ConfigureAutoSync(settingsService);

        // 파일 연결로 실행되었고 볼트가 열려 있으면 가져오기 다이얼로그 표시
        await HandlePendingFileAsync();

        // otpeek:// 딥링크로 실행되었으면 계정 추가 처리
        await HandlePendingAddUriAsync();

        // 설정에 따라 시작 모드 결정
        if (settingsService.Settings.StartMinimized)
        {
            MainWindow.Hide();
        }
    }

    internal static void LogStartup(string message, Exception? exception = null)
    {
        try
        {
            var logDirectory = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "Otpeek");
            Directory.CreateDirectory(logDirectory);

            var details = exception == null ? string.Empty : Environment.NewLine + exception;
            File.AppendAllText(
                Path.Combine(logDirectory, "startup.log"),
                $"{DateTimeOffset.Now:O} {message}{details}{Environment.NewLine}");
        }
        catch
        {
            // Diagnostics must never become another startup failure.
        }
    }

    /// <summary>
    /// 앱이 이미 실행 중일 때 파일을 더블클릭하면 발생하는 재활성화 처리.
    /// 이벤트는 백그라운드 스레드에서 오므로 UI 스레드로 마샬링합니다.
    /// </summary>
    private void OnAppInstanceActivated(object? sender, AppActivationArguments activationArgs)
    {
        // Read the arguments here, synchronously. Data is a proxy into the redirecting
        // instance, which exits as soon as this handler returns. Reading it later on the
        // UI thread intermittently failed with 0x800706BE and dropped the link or file.
        var (path, uri) = ReadActivation(activationArgs);
        if (MainWindow == null)
        {
            // Startup has not created the window yet. Leave the values for OnLaunched,
            // which handles pending files and links after the vault opens.
            if (path != null)
                _pendingImportPath = path;
            if (uri != null)
                _pendingAddUri = uri;
            return;
        }
        MainWindow.DispatcherQueue.TryEnqueue(async () =>
        {
            if (path != null)
                _pendingImportPath = path;
            if (uri != null)
                _pendingAddUri = uri;
            ShowMainWindow();
            await HandlePendingFileAsync();
            await HandlePendingAddUriAsync();
        });
    }

    /// <summary>
    /// 활성화 인자가 파일 연결(.otpvault)이면 첫 번째 파일 경로를 보관합니다.
    /// </summary>
    private void CapturePendingFile(AppActivationArguments activationArgs)
    {
        var (path, uri) = ReadActivation(activationArgs);
        if (path != null)
            _pendingImportPath = path;
        if (uri != null)
            _pendingAddUri = uri;
    }

    /// <summary>
    /// 활성화 인자에서 .otpvault 파일 경로와 otpeek:// 딥링크(otpauth URI)를 꺼냅니다.
    /// </summary>
    private static (string? Path, string? Uri) ReadActivation(AppActivationArguments activationArgs)
    {
        try
        {
            switch (activationArgs.Kind)
            {
                // .otpvault 파일 연결
                case ExtendedActivationKind.File
                    when activationArgs.Data is Windows.ApplicationModel.Activation.IFileActivatedEventArgs fileArgs:
                {
                    var file = fileArgs.Files.FirstOrDefault();
                    return (file != null && !string.IsNullOrEmpty(file.Path) ? file.Path : null, null);
                }

                // otpeek:// 앱 딥링크
                case ExtendedActivationKind.Protocol
                    when activationArgs.Data is Windows.ApplicationModel.Activation.IProtocolActivatedEventArgs protoArgs:
                    return (null, OtpeekDeepLink.ToOtpAuthUri(protoArgs.Uri));
            }
        }
        catch (Exception ex)
        {
            LogStartup($"Could not read {activationArgs.Kind} activation", ex);
        }
        return (null, null);
    }

    /// <summary>
    /// otpeek:// 딥링크로 들어온 otpauth URI 를, 볼트가 열려 있으면 확인을 받은 뒤 추가합니다.
    /// 어떤 웹페이지든 이 링크를 열 수 있으므로 묻지 않고 추가하지 않습니다.
    /// AddFromUri 가 VaultChanged 를 발생시키므로 계정 목록은 자동으로 새로고침됩니다.
    /// </summary>
    private async Task HandlePendingAddUriAsync()
    {
        if (_pendingAddUri == null)
            return;

        var client = Services.GetRequiredService<IOtpClientService>();
        var xamlRoot = MainWindow?.Content?.XamlRoot;
        if (!client.IsUnlocked || xamlRoot == null)
            return; // 볼트를 열지 못했으면 다음 활성화까지 대기

        string uri = _pendingAddUri;
        _pendingAddUri = null; // 소비

        ShowMainWindow();
        try
        {
            var account = OtpeekMethods.ParseOtpauthUri(uri, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
            string name = string.IsNullOrEmpty(account.issuer)
                ? account.accountName
                : $"{account.issuer} ({account.accountName})";
            var dialog = new ContentDialog
            {
                Title = "Add this account?",
                Content = new TextBlock
                {
                    Text = $"A link wants to add \"{name}\" to OTPeek. Add it only if you opened the link yourself.",
                    TextWrapping = TextWrapping.Wrap
                },
                PrimaryButtonText = "Add",
                CloseButtonText = "Cancel",
                DefaultButton = ContentDialogButton.Close,
                XamlRoot = xamlRoot
            };
            if (await dialog.ShowQueuedAsync() == ContentDialogResult.Primary)
                client.AddFromUri(uri); // VaultChanged → 목록 자동 갱신
        }
        catch (Exception ex)
        {
            await ShowMessageAsync(xamlRoot, "Could not add account", OtpErrorText.Describe(ex));
        }
    }

    /// <summary>
    /// 보관된 파일이 있고 볼트가 열려 있으면 가져오기 다이얼로그를 표시합니다.
    /// (최초 실행 복원 경로는 <see cref="UnlockVaultAsync"/>에서 이미 소비했을 수 있음)
    /// </summary>
    private async Task HandlePendingFileAsync()
    {
        if (_pendingImportPath == null)
            return;

        var client = Services.GetRequiredService<IOtpClientService>();
        var xamlRoot = MainWindow?.Content?.XamlRoot;
        if (!client.IsUnlocked || xamlRoot == null)
            return; // 볼트를 열지 못했으면 가져오기하지 않음

        string path = _pendingImportPath;
        _pendingImportPath = null; // 소비
        await ShowImportDialogAsync(client, xamlRoot, path);
    }

    /// <summary>
    /// 시작 시 볼트를 잠금 해제하거나(저장된 VMK/비밀번호), 최초 실행 시 볼트를 생성하고
    /// 레거시 데이터가 있으면 마이그레이션합니다.
    /// </summary>
    private async Task UnlockVaultAsync()
    {
        var client = Services.GetRequiredService<IOtpClientService>();
        var migration = Services.GetRequiredService<ILegacyMigrationService>();
        var xamlRoot = await WaitForMainXamlRootAsync();

        try
        {
            if (client.VaultExists)
            {
                // 기존 볼트: 저장된 키로 열기, 실패 시 마스터 비밀번호로 부트스트랩
                if (client.HasStoredKey)
                {
                    try
                    {
                        client.OpenWithStoredKey();
                        await MigrateLegacyAsync(client, migration, xamlRoot);
                        return;
                    }
                    catch (OtpException)
                    {
                        // 키 손상/불일치 → 비밀번호로 재시도
                    }
                }

                await OpenWithPasswordLoopAsync(client, xamlRoot);
                await MigrateLegacyAsync(client, migration, xamlRoot);
                return;
            }

            // 볼트 없음 + 파일 활성화: 열린 백업을 새 볼트로 복원하는 옵션을 먼저 제공
            if (_pendingImportPath != null)
            {
                bool restored = await TryRestoreFromPendingFileAsync(client, xamlRoot);
                if (restored)
                {
                    _pendingImportPath = null; // 복원으로 소비됨 → 이후 가져오기 다이얼로그 생략
                    return;
                }
                // 사용자가 복원을 취소 → 일반 볼트 생성 흐름으로 진행
            }

            while (!client.VaultExists)
            {
                var (newPassword, joinWebDav) = await PromptCreatePasswordAsync(xamlRoot);
                if (joinWebDav && xamlRoot != null)
                {
                    if (await TryJoinWebDavAsync(client, xamlRoot))
                        break;
                    continue;
                }

                if (string.IsNullOrEmpty(newPassword))
                    return;

                client.CreateVault(newPassword);
                break;
            }

            await MigrateLegacyAsync(client, migration, xamlRoot);
        }
        catch (Exception ex)
        {
            if (xamlRoot != null)
                await ShowMessageAsync(xamlRoot, "Vault error", OtpErrorText.Describe(ex));
        }
    }

    /// <summary>
    /// Brings a v1 (OtpAuthenticator) profile into the open vault. Runs on every unlock while
    /// the v1 file is still in place, so an attempt that failed is retried next launch.
    /// </summary>
    private static async Task MigrateLegacyAsync(
        IOtpClientService client, ILegacyMigrationService migration, XamlRoot? xamlRoot)
    {
        if (!client.IsUnlocked || !migration.HasLegacyData())
            return;
        try
        {
            var result = migration.Migrate(client);
            if (xamlRoot == null || (result.Imported == 0 && result.Skipped == 0 && !result.FoldersLost))
                return;
            string text = $"{result.Imported} account(s) were migrated from the previous version.";
            if (result.Folders > 0)
                text += $" {result.Folders} folder(s) came with them.";
            if (result.Skipped > 0)
                text += $" {result.Skipped} account(s) could not be migrated because their secret key was missing or invalid.";
            if (result.FoldersLost)
                text += " The folders could not be read, so the accounts were added without folders.";
            await ShowMessageAsync(xamlRoot,
                result.Skipped > 0 || result.FoldersLost ? "Migration incomplete" : "Migration complete", text);
        }
        catch (Exception ex)
        {
            if (xamlRoot != null)
                await ShowMessageAsync(xamlRoot, "Migration failed", OtpErrorText.Describe(ex));
        }
    }

    private async Task<XamlRoot?> WaitForMainXamlRootAsync()
    {
        // Window.Activate() returns before the first WinUI content tree is guaranteed
        // to have a XamlRoot. Without this short wait, a fresh install can silently
        // skip the create/unlock dialog and leave the visible page in a locked state.
        for (int attempt = 0; attempt < 50; attempt++)
        {
            if (MainWindow?.Content?.XamlRoot is { } xamlRoot)
                return xamlRoot;

            await Task.Delay(20);
        }

        LogStartup("The main window did not acquire a XamlRoot for the vault dialog.");
        return null;
    }

    private static async Task OpenWithPasswordLoopAsync(IOtpClientService client, XamlRoot? xamlRoot)
    {
        for (int attempt = 0; attempt < 5; attempt++)
        {
            string? password = await PromptPasswordAsync(xamlRoot,
                "Unlock vault", "Enter your master password to unlock the vault:");
            if (string.IsNullOrEmpty(password))
                return;

            try
            {
                client.OpenWithPassword(password);
                return;
            }
            catch (OtpException.WrongPassword)
            {
                if (xamlRoot != null)
                    await ShowMessageAsync(xamlRoot, "Wrong password", "The master password is incorrect. Please try again.");
            }
        }
    }

    private void ConfigureSyncFromSettings(ISettingsService settingsService)
    {
        var client = Services.GetRequiredService<IOtpClientService>();
        var secure = Services.GetRequiredService<ISecureStorageService>();
        var webdav = settingsService.Settings.WebDav;

        if (!client.IsUnlocked)
            return;

        if (!webdav.Enabled || string.IsNullOrWhiteSpace(webdav.Url))
        {
            client.ClearSync();
            return;
        }

        string? password = secure.UnprotectString(webdav.ProtectedPassword);
        try
        {
            client.ConfigureWebDavSync(webdav.Url, webdav.Username, password ?? string.Empty);
        }
        catch
        {
            // 동기화 구성 실패는 앱 시작을 막지 않음
        }
    }

    /// <summary>
    /// Reconfigures the lightweight in-process WebDAV schedule after Settings changes.
    /// The timer only lives while OTPeek is running; all merge/encryption work remains in
    /// the shared core and the UI thread is not blocked by network I/O.
    /// </summary>
    internal void RefreshAutoSyncSchedule()
    {
        var settingsService = Services.GetRequiredService<ISettingsService>();
        ConfigureSyncFromSettings(settingsService);
        ConfigureAutoSync(settingsService);
    }

    private void ConfigureAutoSync(ISettingsService settingsService)
    {
        if (MainWindow == null) return;

        _autoSyncTimer ??= MainWindow.DispatcherQueue.CreateTimer();
        _autoSyncTimer.Stop();
        _autoSyncTimer.Tick -= OnAutoSyncTick;
        UpdateTraySyncStatus();

        var webDav = settingsService.Settings.WebDav;
        if (!webDav.Enabled || !webDav.AutoSync || string.IsNullOrWhiteSpace(webDav.Url))
            return;

        _autoSyncTimer.Interval = TimeSpan.FromMinutes(Math.Clamp(webDav.SyncIntervalMinutes, 5, 60));
        _autoSyncTimer.IsRepeating = true;
        _autoSyncTimer.Tick += OnAutoSyncTick;
        _autoSyncTimer.Start();
    }

    private async void OnAutoSyncTick(
        Microsoft.UI.Dispatching.DispatcherQueueTimer sender,
        object args)
    {
        if (_autoSyncRunning) return;

        var settingsService = Services.GetRequiredService<ISettingsService>();
        var webDav = settingsService.Settings.WebDav;
        var client = Services.GetRequiredService<IOtpClientService>();
        if (!webDav.Enabled || !webDav.AutoSync || !client.IsUnlocked)
            return;

        _autoSyncRunning = true;
        try
        {
            await Task.Run(client.Sync);
            await RecordSyncResultAsync(null);
        }
        catch (Exception ex)
        {
            // A network failure must not interrupt codes, but it must not stay hidden either:
            // the user would think that other devices have the latest accounts.
            await RecordSyncResultAsync(OtpErrorText.Describe(ex));
        }
        finally
        {
            _autoSyncRunning = false;
        }
    }

    /// <summary>Raised on the UI thread after a sync succeeded or failed.</summary>
    internal event EventHandler? SyncResultRecorded;

    /// <summary>
    /// Keeps the result for the Settings page and mentions a failure on the tray icon.
    /// Reads the settings again: they may have been reloaded or reset during the sync.
    /// </summary>
    /// <returns>Whether the settings were saved.</returns>
    internal async Task<bool> RecordSyncResultAsync(string? error)
    {
        var settingsService = Services.GetRequiredService<ISettingsService>();
        var webDav = settingsService.Settings.WebDav;
        if (!webDav.Enabled)
            return false;

        webDav.LastSyncError = error;
        if (error == null)
            webDav.LastSyncTime = DateTime.UtcNow;
        UpdateTraySyncStatus();
        SyncResultRecorded?.Invoke(this, EventArgs.Empty);
        try
        {
            await settingsService.SaveAsync();
            return true;
        }
        catch (Exception ex)
        {
            LogStartup("Could not save the sync result", ex);
            return false;
        }
    }

    private void UpdateTraySyncStatus()
    {
        if (_trayIcon == null)
            return;
        var webDav = Services.GetRequiredService<ISettingsService>().Settings.WebDav;
        _trayIcon.ToolTipText = webDav.Enabled && !string.IsNullOrEmpty(webDav.LastSyncError)
            ? "OTPeek: sync failed, see Settings"
            : "OTPeek";
    }

    /// <summary>Tells the user that an action failed. Safe to await from an event handler.</summary>
    internal static async Task ShowErrorAsync(string title, Exception error)
    {
        try
        {
            if (MainWindow?.Content?.XamlRoot is { } xamlRoot)
                await ShowMessageAsync(xamlRoot, title, OtpErrorText.Describe(error));
        }
        catch (Exception ex)
        {
            LogStartup($"Could not show \"{title}\"", ex);
        }
    }

    internal const string ReplaceWhileSyncingText =
        "WebDAV sync is on, so the next sync could undo a replacement. " +
        "Merge the backup instead, or turn sync off and leave it off.";

    internal static bool IsSyncOn
    {
        get
        {
            var webDav = Services.GetRequiredService<ISettingsService>().Settings.WebDav;
            return webDav.Enabled && !string.IsNullOrWhiteSpace(webDav.Url);
        }
    }

    // --- 마스터 비밀번호 다이얼로그 ---

    private static async Task<(string? Password, bool JoinWebDav)> PromptCreatePasswordAsync(XamlRoot? xamlRoot)
    {
        if (xamlRoot == null) return (null, false);

        var passwordBox = new PasswordBox { PlaceholderText = "Master password", Margin = new Thickness(0, 8, 0, 0) };
        var confirmBox = new PasswordBox { PlaceholderText = "Confirm password" };
        var errorText = new TextBlock
        {
            Foreground = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.OrangeRed),
            Visibility = Visibility.Collapsed,
            TextWrapping = TextWrapping.Wrap
        };

        var dialog = new ContentDialog
        {
            Title = "Create master password",
            Content = new StackPanel
            {
                Spacing = 8,
                Children =
                {
                    new TextBlock
                    {
                        Text = "Your accounts are protected by an end-to-end-encrypted vault. Choose a master password. It cannot be recovered if lost.",
                        TextWrapping = TextWrapping.Wrap
                    },
                    passwordBox,
                    confirmBox,
                    errorText
                }
            },
            PrimaryButtonText = "Create",
            SecondaryButtonText = "Join WebDAV vault",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = xamlRoot
        };

        dialog.PrimaryButtonClick += (s, e) =>
        {
            if (passwordBox.Password.Length < 8)
            {
                errorText.Text = "Use at least 8 characters.";
                ScreenReader.ShowError(errorText);
                e.Cancel = true;
            }
            else if (passwordBox.Password != confirmBox.Password)
            {
                errorText.Text = "Passwords do not match.";
                ScreenReader.ShowError(errorText);
                e.Cancel = true;
            }
        };

        var result = await dialog.ShowQueuedAsync();
        return (result == ContentDialogResult.Primary ? passwordBox.Password : null,
            result == ContentDialogResult.Secondary);
    }

    private static async Task<string?> PromptPasswordAsync(XamlRoot? xamlRoot, string title, string message)
    {
        if (xamlRoot == null) return null;

        var passwordBox = new PasswordBox { PlaceholderText = "Master password" };
        var dialog = new ContentDialog
        {
            Title = title,
            Content = new StackPanel
            {
                Spacing = 8,
                Children =
                {
                    new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap },
                    passwordBox
                }
            },
            PrimaryButtonText = "Unlock",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = xamlRoot
        };

        var result = await dialog.ShowQueuedAsync();
        return result == ContentDialogResult.Primary ? passwordBox.Password : null;
    }

    private static async Task ShowMessageAsync(XamlRoot xamlRoot, string title, string message)
    {
        var dialog = new ContentDialog
        {
            Title = title,
            Content = message,
            CloseButtonText = "OK",
            XamlRoot = xamlRoot
        };
        await dialog.ShowQueuedAsync();
    }

    // --- 파일 연결(.otpvault) 가져오기 / 복원 다이얼로그 ---

    private const string MergeTooltip =
        "Merge adds accounts you don't have yet and restores ones you deleted by mistake. " +
        "Turn it off to replace your entire vault with the contents of this backup.";

    /// <summary>
    /// 열린 .otpvault 백업을 기존 볼트로 가져오는 다이얼로그.
    /// 백업 비밀번호 + 병합 체크박스(기본 켜짐) → <see cref="IOtpClientService.ImportBackup"/>.
    /// v2 컨테이너가 아니면 레거시 v1으로 자동 재시도하며, 잘못된 비밀번호는 다이얼로그를 열어둔 채 재시도합니다.
    /// </summary>
    private static async Task ShowImportDialogAsync(IOtpClientService client, XamlRoot xamlRoot, string filePath)
    {
        byte[] data;
        try
        {
            data = await File.ReadAllBytesAsync(filePath);
        }
        catch (Exception ex)
        {
            await ShowMessageAsync(xamlRoot, "Import failed", $"Could not read the backup file: {ex.Message}");
            return;
        }

        var passwordBox = new PasswordBox { PlaceholderText = "Backup password" };
        var mergeCheck = new CheckBox { Content = "Merge with existing accounts", IsChecked = true };
        ToolTipService.SetToolTip(mergeCheck, MergeTooltip);
        var mergeHint = new TextBlock
        {
            Text = MergeTooltip,
            TextWrapping = TextWrapping.Wrap,
            Opacity = 0.7,
            FontSize = 12
        };
        var errorText = new TextBlock
        {
            Foreground = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.OrangeRed),
            Visibility = Visibility.Collapsed,
            TextWrapping = TextWrapping.Wrap
        };

        var dialog = new ContentDialog
        {
            Title = "Import backup",
            Content = new StackPanel
            {
                Spacing = 8,
                Children =
                {
                    new TextBlock
                    {
                        Text = $"Import accounts from \"{Path.GetFileName(filePath)}\". Enter the password used to encrypt this backup.",
                        TextWrapping = TextWrapping.Wrap
                    },
                    passwordBox,
                    mergeCheck,
                    mergeHint,
                    errorText
                }
            },
            PrimaryButtonText = "Import",
            CloseButtonText = "Cancel",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = xamlRoot
        };

        uint importedCount = 0;
        bool imported = false;
        // Another dialog cannot open on top of this one, so a second click confirms.
        bool replaceConfirmed = false;
        mergeCheck.Click += (s, e) =>
        {
            replaceConfirmed = false;
            errorText.Visibility = Visibility.Collapsed;
        };

        dialog.PrimaryButtonClick += (s, e) =>
        {
            if (string.IsNullOrEmpty(passwordBox.Password))
            {
                errorText.Text = "Password cannot be empty.";
                ScreenReader.ShowError(errorText);
                e.Cancel = true;
                return;
            }

            bool merge = mergeCheck.IsChecked == true;
            if (!merge && (IsSyncOn || !replaceConfirmed))
            {
                replaceConfirmed = true;
                errorText.Text = IsSyncOn
                    ? ReplaceWhileSyncingText
                    : "This removes current accounts and folders that are not in the backup and cannot be undone. " +
                      "Choose Import again to replace them.";
                ScreenReader.ShowError(errorText);
                e.Cancel = true;
                return;
            }

            try
            {
                try
                {
                    // v2 컨테이너 우선
                    importedCount = client.ImportBackup(data, passwordBox.Password, merge);
                }
                catch (OtpException.Corrupt)
                {
                    // v2가 아니면 레거시 v1 .otpbackup으로 재시도
                    importedCount = client.ImportBackupV1(data, passwordBox.Password, merge);
                }
                imported = true;
            }
            catch (OtpException.WrongPassword)
            {
                errorText.Text = "The password is incorrect. Please try again.";
                ScreenReader.ShowError(errorText);
                e.Cancel = true;
            }
            catch (OtpException ex)
            {
                errorText.Text = $"Import failed: {OtpErrorText.Describe(ex)}";
                ScreenReader.ShowError(errorText);
                e.Cancel = true;
            }
        };

        await dialog.ShowQueuedAsync();

        if (imported)
            await ShowMessageAsync(xamlRoot, "Import complete",
                $"Imported {importedCount} account{(importedCount == 1 ? "" : "s")} from the backup.");
    }

    /// <summary>
    /// 최초 실행(볼트 없음) 시 열린 .otpvault 백업으로 볼트를 새로 만드는 복원 다이얼로그.
    /// 마스터 비밀번호를 받아 <see cref="IOtpClientService.RestoreFromBlob"/>를 호출합니다.
    /// 복원 성공 시 <c>true</c>, 사용자가 취소하면 <c>false</c>(일반 볼트 생성 흐름으로 진행).
    /// </summary>
    private async Task<bool> TryRestoreFromPendingFileAsync(IOtpClientService client, XamlRoot? xamlRoot)
    {
        if (xamlRoot == null || _pendingImportPath == null)
            return false;

        byte[] data;
        try
        {
            data = await File.ReadAllBytesAsync(_pendingImportPath);
        }
        catch
        {
            return false; // 파일을 읽지 못하면 일반 생성 흐름으로
        }

        var passwordBox = new PasswordBox { PlaceholderText = "Master password" };
        var errorText = new TextBlock
        {
            Foreground = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.OrangeRed),
            Visibility = Visibility.Collapsed,
            TextWrapping = TextWrapping.Wrap
        };

        var dialog = new ContentDialog
        {
            Title = "Restore from this backup",
            Content = new StackPanel
            {
                Spacing = 8,
                Children =
                {
                    new TextBlock
                    {
                        Text = $"There is no vault on this device yet. Restore \"{Path.GetFileName(_pendingImportPath)}\" as a new vault? " +
                               "Enter the password of the backup. It becomes the master password on this device.",
                        TextWrapping = TextWrapping.Wrap
                    },
                    passwordBox,
                    errorText
                }
            },
            PrimaryButtonText = "Restore",
            CloseButtonText = "Set up manually",
            DefaultButton = ContentDialogButton.Primary,
            XamlRoot = xamlRoot
        };

        bool restored = false;

        dialog.PrimaryButtonClick += (s, e) =>
        {
            if (string.IsNullOrEmpty(passwordBox.Password))
            {
                errorText.Text = "Password cannot be empty.";
                ScreenReader.ShowError(errorText);
                e.Cancel = true;
                return;
            }

            try
            {
                client.RestoreFromBlob(data, passwordBox.Password);
                restored = true;
            }
            catch (OtpException.WrongPassword)
            {
                errorText.Text = "The backup password is incorrect. Please try again.";
                ScreenReader.ShowError(errorText);
                e.Cancel = true;
            }
            catch (Exception ex)
            {
                errorText.Text = $"Restore failed: {OtpErrorText.Describe(ex)}";
                ScreenReader.ShowError(errorText);
                e.Cancel = true;
            }
        };

        await dialog.ShowQueuedAsync();
        return restored;
    }

    private static IServiceProvider ConfigureServices()
    {
        var services = new ServiceCollection();

        // Core 서비스 등록
        services.AddCoreServices();
        services.AddWindowsPlatformServices();

        // ViewModels 등록
        services.AddTransient<MainViewModel>();
        services.AddTransient<AccountListViewModel>();
        services.AddTransient<AccountEditViewModel>();
        services.AddTransient<TrayPopupViewModel>();
        services.AddTransient<SettingsViewModel>();
        services.AddTransient<QrScannerViewModel>();

        return services.BuildServiceProvider();
    }

    private void InitializeTrayIcon()
    {
        try
        {
            _trayIcon = new TaskbarIcon
            {
                ToolTipText = "OTPeek",
                // Use the same multi-resolution artwork as the packaged executable.
                // The previous generated "OTP" tile looked unrelated to the app icon.
                IconSource = new BitmapImage(
                    new Uri("ms-appx:///Assets/Logo/app.ico", UriKind.Absolute))
            };
        }
        catch (Exception ex)
        {
            // 트레이 아이콘 초기화 실패 시 로그
            var logPath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "Otpeek", "app.log");
            Directory.CreateDirectory(Path.GetDirectoryName(logPath)!);
            File.AppendAllText(logPath, $"[{DateTime.Now}] TrayIcon Error: {ex}\n");
            return;
        }

        // 좌클릭: 팝업 표시
        _trayIcon.LeftClickCommand = new RelayCommand(ShowTrayPopup);

        // Right-click stays a native Win32 menu. H.NotifyIcon invokes this command
        // immediately before it materializes PopupMenu, so rebuilding the lightweight
        // XAML model here gives the native menu fresh values without creating a Window.
        _trayContextMenu = new MenuFlyout();
        _trayIcon.ContextMenuMode = ContextMenuMode.PopupMenu;
        _trayIcon.ContextFlyout = _trayContextMenu;
        _trayIcon.RightClickCommand = new RelayCommand(RefreshTrayContextMenu);

        // 더블클릭: 메인 창 표시
        _trayIcon.DoubleClickCommand = new RelayCommand(ShowMainWindow);
        UpdateTraySyncStatus();

        // 트레이 아이콘 강제 생성
        _trayIcon.ForceCreate();
    }

    private void RefreshTrayContextMenu()
    {
        if (_trayContextMenu == null)
            return;

        _trayContextMenu.Items.Clear();

        long nowMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        var codes = GetLiveTrayOtpCodes(nowMs);
        if (codes.Count == 0)
        {
            _trayContextMenu.Items.Add(new MenuFlyoutItem
            {
                Text = "No OTP codes available",
                IsEnabled = false
            });
        }
        else
        {
            foreach (var accountCode in codes)
            {
                string accountId = accountCode.account.id;
                _trayContextMenu.Items.Add(new MenuFlyoutItem
                {
                    Text = GetTrayOtpMenuText(accountCode, nowMs),
                    Command = new RelayCommand(() => _ = CopyTrayOtpAsync(accountId))
                });
            }
        }

        _trayContextMenu.Items.Add(new MenuFlyoutSeparator());
        _trayContextMenu.Items.Add(new MenuFlyoutItem
        {
            Text = "Open OTPeek",
            Command = new RelayCommand(ShowMainWindow)
        });
        _trayContextMenu.Items.Add(new MenuFlyoutItem
        {
            Text = "Settings",
            Command = new RelayCommand(OpenSettings)
        });
        _trayContextMenu.Items.Add(new MenuFlyoutSeparator());
        _trayContextMenu.Items.Add(new MenuFlyoutItem
        {
            Text = "Exit",
            Command = new RelayCommand(Exit)
        });
    }

    private static IReadOnlyList<AccountCode> GetLiveTrayOtpCodes(long nowMs)
    {
        try
        {
            var client = Services.GetRequiredService<IOtpClientService>();
            if (!client.IsUnlocked)
                return Array.Empty<AccountCode>();

            return client.CodesAt(nowMs)
                .OrderByDescending(item => item.account.isFavorite)
                .ThenBy(item => item.account.sortOrder)
                .ThenBy(item => item.account.issuer ?? string.Empty, StringComparer.OrdinalIgnoreCase)
                .ThenBy(item => item.account.accountName, StringComparer.OrdinalIgnoreCase)
                .Take(MaxTrayOtpItems)
                .ToList();
        }
        catch
        {
            return Array.Empty<AccountCode>();
        }
    }

    private static string GetTrayOtpMenuText(AccountCode accountCode, long nowMs)
    {
        var account = accountCode.account;
        string name = string.IsNullOrWhiteSpace(account.issuer)
            ? account.accountName
            : string.IsNullOrWhiteSpace(account.accountName)
                ? account.issuer!
                : $"{account.issuer} ({account.accountName})";

        if (name.Length > TrayContextMenuNameMaxLength)
            name = name[..(TrayContextMenuNameMaxLength - 1)] + "…";

        string formattedCode = QuickOtpCodeProvider.FormatCode(accountCode.code.code);
        string validity = account.otpType == OtpType.Hotp
            ? "HOTP"
            : $"{Math.Max(0, (accountCode.code.validUntil - nowMs) / 1000)}s";

        // Win32 menu text after a tab is rendered as a right-aligned accelerator column.
        return $"{name}\t{formattedCode}  ·  {validity}";
    }

    private static async Task CopyTrayOtpAsync(string accountId)
    {
        try
        {
            var client = Services.GetRequiredService<IOtpClientService>();
            if (!client.IsUnlocked)
                return;

            // Generate again at selection time: even if the user holds the native menu
            // open across a TOTP boundary, the copied value is always current.
            var freshCode = client.Code(accountId);
            if (string.IsNullOrWhiteSpace(freshCode.code))
                return;

            var settings = Services.GetRequiredService<ISettingsService>().Settings;
            var clipboard = Services.GetRequiredService<IClipboardService>();
            await clipboard.CopyAsync(freshCode.code, settings.ClipboardClearSeconds);
        }
        catch
        {
            // A tray action must never terminate the app if the vault is being locked.
        }
    }

    private void OpenSettings()
    {
        ShowMainWindow();
        if (MainWindow is MainWindow mainWindow)
            mainWindow.NavigateToSettings();
    }

    private void ShowTrayPopup()
    {
        if (_trayPopupWindow != null)
        {
            try
            {
                BringToFront(_trayPopupWindow);
                return;
            }
            catch (Exception ex)
            {
                // Already closed without telling us (COMException, or ObjectDisposedException
                // depending on the HRESULT). This runs in a tray DispatcherQueue callback,
                // where any exception ends the process, so open a new one instead.
                LogStartup("Tray popup was already closed", ex);
                _trayPopupWindow = null;
            }
        }

        var popup = new TrayPopupWindow();
        _trayPopupWindow = popup;
        popup.PopupClosed += OnTrayPopupClosed;
        BringToFront(popup);
    }

    /// <summary>
    /// Activate alone can leave the popup behind the taskbar's overflow flyout. It then gets
    /// no keys, and is never deactivated, so neither Esc nor a click elsewhere closes it.
    /// </summary>
    private static void BringToFront(Window window)
    {
        window.Activate();
        SetForegroundWindow(WinRT.Interop.WindowNative.GetWindowHandle(window));
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    private void OnTrayPopupClosed(object? sender, EventArgs e)
    {
        if (sender is TrayPopupWindow popup)
            popup.PopupClosed -= OnTrayPopupClosed;

        if (ReferenceEquals(_trayPopupWindow, sender))
            _trayPopupWindow = null;
    }

    private void ShowMainWindow()
    {
        if (MainWindow != null)
        {
            MainWindow.Show();
            MainWindow.Activate();
        }
    }

    public void HideToTray()
    {
        MainWindow?.Hide();
    }

    public new void Exit()
    {
        _autoSyncTimer?.Stop();
        _autoSyncTimer = null;
        _trayPopupWindow?.Close();
        _trayPopupWindow = null;
        _trayContextMenu = null;
        _trayIcon?.Dispose();
        MainWindow?.Close();
        Environment.Exit(0);
    }
}

/// <summary>
/// 간단한 RelayCommand 구현
/// </summary>
public class RelayCommand : System.Windows.Input.ICommand
{
    private readonly Action _execute;
    private readonly Func<bool>? _canExecute;

    public RelayCommand(Action execute, Func<bool>? canExecute = null)
    {
        _execute = execute;
        _canExecute = canExecute;
    }

    public event EventHandler? CanExecuteChanged;

    public bool CanExecute(object? parameter) => _canExecute?.Invoke() ?? true;

    public void Execute(object? parameter) => _execute();

    public void RaiseCanExecuteChanged() => CanExecuteChanged?.Invoke(this, EventArgs.Empty);
}
