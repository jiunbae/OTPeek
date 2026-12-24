using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using System.Collections.ObjectModel;
using Otpeek.Core.Windows;
using Otpeek.Core.Windows.Services;
using Uniffi.Otpeek;

namespace Otpeek.App.ViewModels;

/// <summary>
/// 계정 편집/추가 ViewModel
/// </summary>
public partial class AccountEditViewModel : BaseViewModel
{
    private readonly IOtpClientService _client;

    private OtpAccount? _originalAccount;

    [ObservableProperty]
    private bool _isEditMode;

    [ObservableProperty]
    private string _issuer = string.Empty;

    [ObservableProperty]
    private string _accountName = string.Empty;

    [ObservableProperty]
    private string _secretKey = string.Empty;

    [ObservableProperty]
    private OtpType _selectedType = OtpType.Totp;

    [ObservableProperty]
    private HashAlgorithm _selectedAlgorithm = HashAlgorithm.Sha1;

    [ObservableProperty]
    private int _digits = 6;

    [ObservableProperty]
    private int _period = 30;

    [ObservableProperty]
    private ulong _counter;

    [ObservableProperty]
    private bool _isFavorite;

    [ObservableProperty]
    private string? _selectedFolderId;

    [ObservableProperty]
    private string _selectedColor = "#0078D4";

    [ObservableProperty]
    private string? _validationError;

    [ObservableProperty]
    private bool _isValid;

    public event EventHandler<OtpAccount>? Saved;
    public event EventHandler? Cancelled;

    public IReadOnlyList<OtpType> OtpTypes { get; } = Enum.GetValues<OtpType>();
    public IReadOnlyList<HashAlgorithm> Algorithms { get; } = Enum.GetValues<HashAlgorithm>();
    public IReadOnlyList<int> DigitOptions { get; } = new[] { 6, 7, 8 };
    public IReadOnlyList<int> PeriodOptions { get; } = new[] { 30, 60 };
    public ObservableCollection<FolderOption> FolderOptions { get; } = new();

    public AccountEditViewModel(IOtpClientService client)
    {
        _client = client;
    }

    public void InitializeForAdd()
    {
        IsEditMode = false;
        ErrorMessage = null;
        _originalAccount = null;

        Issuer = string.Empty;
        AccountName = string.Empty;
        SecretKey = string.Empty;
        SelectedType = OtpType.Totp;
        SelectedAlgorithm = HashAlgorithm.Sha1;
        Digits = 6;
        Period = 30;
        Counter = 0;
        IsFavorite = false;
        SelectedFolderId = null;
        SelectedColor = "#0078D4";
        LoadFolderOptions();

        Validate();
    }

    public void InitializeForEdit(OtpAccount account)
    {
        IsEditMode = true;
        ErrorMessage = null;
        _originalAccount = account;

        Issuer = account.issuer ?? string.Empty;
        AccountName = account.accountName;
        SecretKey = account.secret;
        SelectedType = account.otpType;
        SelectedAlgorithm = account.algorithm;
        Digits = (int)account.digits;
        Period = (int)account.period;
        Counter = account.counter;
        IsFavorite = account.isFavorite;
        SelectedFolderId = account.folderId;
        SelectedColor = string.IsNullOrWhiteSpace(account.color) ? "#0078D4" : account.color!;
        LoadFolderOptions();

        Validate();
    }

    /// <summary>
    /// otpauth:// URI로 초기화 (미리보기 용도로 코어 파서를 사용)
    /// </summary>
    public bool InitializeFromUri(string uri)
    {
        OtpAccount account;
        try
        {
            account = OtpeekMethods.ParseOtpauthUri(uri, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
        }
        catch (OtpException ex)
        {
            ValidationError = OtpErrorText.Describe(ex);
            return false;
        }

        IsEditMode = false;
        ErrorMessage = null;
        _originalAccount = null;

        Issuer = account.issuer ?? string.Empty;
        AccountName = account.accountName;
        SecretKey = account.secret;
        SelectedType = account.otpType;
        SelectedAlgorithm = account.algorithm;
        Digits = (int)account.digits;
        Period = (int)account.period;
        Counter = account.counter;
        IsFavorite = account.isFavorite;
        SelectedFolderId = account.folderId;
        SelectedColor = string.IsNullOrWhiteSpace(account.color) ? "#0078D4" : account.color!;
        LoadFolderOptions();

        Validate();
        return true;
    }

    private void Validate()
    {
        ValidationError = null;

        if (string.IsNullOrWhiteSpace(AccountName))
        {
            ValidationError = "Account name is required";
            IsValid = false;
            return;
        }

        if (string.IsNullOrWhiteSpace(SecretKey))
        {
            ValidationError = "Secret key is required";
            IsValid = false;
            return;
        }

        if (!OtpeekMethods.ValidateSecret(SecretKey))
        {
            ValidationError = "Invalid secret key format (must be Base32)";
            IsValid = false;
            return;
        }

        IsValid = true;
    }

    partial void OnAccountNameChanged(string value) => Validate();
    partial void OnSecretKeyChanged(string value) => Validate();

    [RelayCommand(CanExecute = nameof(IsValid))]
    private async Task SaveAsync()
    {
        if (!IsValid) return;

        await ExecuteAsync(() =>
        {
            OtpAccount saved;

            if (IsEditMode && _originalAccount != null)
            {
                // A sync or a used HOTP code may have changed the account while the editor was
                // open, so write only the fields the user changed.
                var before = _originalAccount;
                var now = _client.GetAccount(before.id) ?? before;
                string? issuer = string.IsNullOrWhiteSpace(Issuer) ? null : Issuer;
                string colorBefore = string.IsNullOrWhiteSpace(before.color) ? "#0078D4" : before.color!;
                var updated = now with
                {
                    issuer = Changed(issuer, before.issuer, now.issuer),
                    accountName = Changed(AccountName, before.accountName, now.accountName),
                    secret = Changed(SecretKey, before.secret, now.secret),
                    otpType = Changed(SelectedType, before.otpType, now.otpType),
                    algorithm = Changed(SelectedAlgorithm, before.algorithm, now.algorithm),
                    digits = Changed((uint)Digits, before.digits, now.digits),
                    period = Changed((uint)Period, before.period, now.period),
                    counter = Changed(Counter, before.counter, now.counter),
                    folderId = Changed(SelectedFolderId, before.folderId, now.folderId),
                    isFavorite = Changed(IsFavorite, before.isFavorite, now.isFavorite),
                    color = Changed(SelectedColor, colorBefore, now.color)
                };
                saved = _client.UpdateAccount(updated);
            }
            else
            {
                var account = OtpAccountExtensions.NewAccount(
                    secret: SecretKey,
                    type: SelectedType,
                    issuer: Issuer,
                    accountName: AccountName,
                    algorithm: SelectedAlgorithm,
                    digits: (uint)Digits,
                    period: (uint)Period,
                    counter: Counter,
                    folderId: SelectedFolderId) with
                {
                    isFavorite = IsFavorite,
                    color = SelectedColor
                };
                saved = _client.AddAccount(account);
            }

            Saved?.Invoke(this, saved);
            return Task.CompletedTask;
        });
    }

    private static T Changed<T>(T edited, T before, T now) =>
        EqualityComparer<T>.Default.Equals(edited, before) ? now : edited;

    [RelayCommand]
    private void Cancel()
    {
        Cancelled?.Invoke(this, EventArgs.Empty);
    }

    [RelayCommand]
    private void GenerateRandomKey()
    {
        SecretKey = SecretGenerator.RandomBase32();
    }

    private void LoadFolderOptions()
    {
        FolderOptions.Clear();
        FolderOptions.Add(new FolderOption(null, "Uncategorized"));

        if (!_client.IsUnlocked) return;
        foreach (var folder in _client.ListFolders())
            FolderOptions.Add(new FolderOption(folder.id, folder.name));
    }
}

public sealed record FolderOption(string? Id, string Name);
