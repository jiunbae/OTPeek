using Microsoft.Extensions.DependencyInjection;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Otpeek.App.ViewModels;
using Uniffi.Otpeek;

namespace Otpeek.App.Views;

/// <summary>
/// 계정 편집/추가 뷰
/// </summary>
public sealed partial class AccountEditView : UserControl
{
    public AccountEditViewModel ViewModel { get; }

    public event EventHandler? CloseRequested;

    public AccountEditView()
    {
        try
        {
            this.InitializeComponent();
        }
        catch (Exception ex)
        {
            App.LogStartup("Account editor XAML initialization failed", ex);
            throw;
        }

        ViewModel = App.Services.GetRequiredService<AccountEditViewModel>();

        // ViewModel 이벤트 연결
        ViewModel.Saved += OnSaved;
        ViewModel.Cancelled += OnCancelled;
        ViewModel.PropertyChanged += OnViewModelPropertyChanged;
        TypeComboBox.SelectionChanged += OnTypeSelectionChanged;

        // 바인딩 설정
        SetupBindings();
    }

    private void SetupBindings()
    {
        IssuerTextBox.TextChanged += (s, e) => ViewModel.Issuer = IssuerTextBox.Text;
        AccountNameTextBox.TextChanged += (s, e) => ViewModel.AccountName = AccountNameTextBox.Text;
        SecretKeyTextBox.TextChanged += (s, e) => ViewModel.SecretKey = SecretKeyTextBox.Text;
    }

    private void OnViewModelPropertyChanged(object? sender, System.ComponentModel.PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(ViewModel.IsEditMode):
                TitleText.Text = ViewModel.IsEditMode ? "Edit Account" : "Add Account";
                break;

            case nameof(ViewModel.ValidationError):
                ValidationErrorBar.IsOpen = !string.IsNullOrEmpty(ViewModel.ValidationError);
                ValidationErrorBar.Message = ViewModel.ValidationError ?? string.Empty;
                break;

            case nameof(ViewModel.ErrorMessage):
                ValidationErrorBar.IsOpen = !string.IsNullOrEmpty(ViewModel.ErrorMessage);
                ValidationErrorBar.Message = ViewModel.ErrorMessage ?? string.Empty;
                break;

            case nameof(ViewModel.IsValid):
                SaveButton.IsEnabled = ViewModel.IsValid;
                break;
        }
    }

    /// <summary>
    /// 새 계정 추가 모드로 초기화
    /// </summary>
    public void InitializeForAdd()
    {
        ViewModel.InitializeForAdd();
        UpdateUI();
    }

    /// <summary>
    /// 편집 모드로 초기화
    /// </summary>
    public void InitializeForEdit(OtpAccount account)
    {
        ViewModel.InitializeForEdit(account);
        UpdateUI();
    }

    /// <summary>
    /// URI로 초기화
    /// </summary>
    public bool InitializeFromUri(string uri)
    {
        var result = ViewModel.InitializeFromUri(uri);
        if (result)
        {
            UpdateUI();
        }
        return result;
    }

    private void UpdateUI()
    {
        IssuerTextBox.Text = ViewModel.Issuer;
        AccountNameTextBox.Text = ViewModel.AccountName;
        SecretKeyTextBox.Text = ViewModel.SecretKey;
        ShowSecretButton.Visibility = ViewModel.IsEditMode ? Visibility.Visible : Visibility.Collapsed;
        SecretKeyRow.Visibility = ViewModel.IsEditMode ? Visibility.Collapsed : Visibility.Visible;
        // A random key would replace the one the service knows.
        GenerateKeyButton.Visibility = SecretKeyRow.Visibility;

        // ComboBox 선택
        TypeComboBox.SelectedIndex = (int)ViewModel.SelectedType;
        AlgorithmComboBox.SelectedIndex = (int)ViewModel.SelectedAlgorithm;
        DigitsComboBox.SelectedIndex = ViewModel.Digits switch { 7 => 1, 8 => 2, _ => 0 };
        PeriodNumberBox.Value = Math.Max(1, ViewModel.Period);
        CounterNumberBox.Value = ViewModel.Counter;
        FavoriteToggle.IsOn = ViewModel.IsFavorite;

        FolderComboBox.ItemsSource = ViewModel.FolderOptions;
        FolderComboBox.SelectedItem = ViewModel.FolderOptions.FirstOrDefault(
            option => option.Id == ViewModel.SelectedFolderId) ?? ViewModel.FolderOptions.FirstOrDefault();

        // Other apps offer other colors. Leave the list empty for those, so that saving keeps them.
        ColorComboBox.SelectedIndex = -1;
        foreach (var item in ColorComboBox.Items.OfType<ComboBoxItem>())
        {
            if (string.Equals(item.Tag?.ToString(), ViewModel.SelectedColor, StringComparison.OrdinalIgnoreCase))
            {
                ColorComboBox.SelectedItem = item;
                break;
            }
        }
        UpdateTypeFields();
    }

    public void FocusFirstField()
    {
        // The fields do not exist until the editor is laid out for the first time, and the
        // focus would stay on the close button.
        UpdateLayout();
        if (IssuerTextBox.Focus(FocusState.Programmatic))
            return;

        void OnLoaded(object sender, RoutedEventArgs e)
        {
            IssuerTextBox.Loaded -= OnLoaded;
            IssuerTextBox.Focus(FocusState.Programmatic);
        }
        IssuerTextBox.Loaded += OnLoaded;
    }

    private void OnCloseClick(object sender, RoutedEventArgs e)
    {
        CloseRequested?.Invoke(this, EventArgs.Empty);
    }

    private void OnCancelClick(object sender, RoutedEventArgs e)
    {
        ViewModel.CancelCommand.Execute(null);
    }

    private async void OnSaveClick(object sender, RoutedEventArgs e)
    {
        // ComboBox 값 업데이트
        ViewModel.SelectedType = TypeComboBox.SelectedIndex == 0 ? OtpType.Totp : OtpType.Hotp;
        ViewModel.SelectedAlgorithm = (HashAlgorithm)AlgorithmComboBox.SelectedIndex;
        ViewModel.Digits = DigitsComboBox.SelectedIndex switch { 1 => 7, 2 => 8, _ => 6 };
        double periodValue = PeriodNumberBox.Value;
        ViewModel.Period = double.IsNaN(periodValue) || double.IsInfinity(periodValue)
            ? 30
            : (int)Math.Max(1, periodValue);
        double counterValue = CounterNumberBox.Value;
        ViewModel.Counter = double.IsNaN(counterValue) || double.IsInfinity(counterValue)
            ? 0
            : (ulong)Math.Max(0, counterValue);
        ViewModel.IsFavorite = FavoriteToggle.IsOn;
        ViewModel.SelectedFolderId = (FolderComboBox.SelectedItem as FolderOption)?.Id;
        ViewModel.SelectedColor = (ColorComboBox.SelectedItem as ComboBoxItem)?.Tag?.ToString() ?? ViewModel.SelectedColor;

        await ViewModel.SaveCommand.ExecuteAsync(null);
    }

    private void OnShowSecretClick(object sender, RoutedEventArgs e)
    {
        SecretKeyRow.Visibility = Visibility.Visible;
        // The button is about to disappear, so move the focus to what it showed.
        UpdateLayout();
        SecretKeyTextBox.Focus(FocusState.Programmatic);
        ShowSecretButton.Visibility = Visibility.Collapsed;
    }

    private void OnGenerateKeyClick(object sender, RoutedEventArgs e)
    {
        ViewModel.GenerateRandomKeyCommand.Execute(null);
        SecretKeyTextBox.Text = ViewModel.SecretKey;
    }

    private void OnTypeSelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        UpdateTypeFields();
    }

    private void UpdateTypeFields()
    {
        bool isHotp = TypeComboBox.SelectedIndex == 1;
        PeriodNumberBox.Visibility = isHotp ? Visibility.Collapsed : Visibility.Visible;
        CounterNumberBox.Visibility = isHotp ? Visibility.Visible : Visibility.Collapsed;
    }

    private void OnSaved(object? sender, OtpAccount account)
    {
        CloseRequested?.Invoke(this, EventArgs.Empty);
    }

    private void OnCancelled(object? sender, EventArgs e)
    {
        CloseRequested?.Invoke(this, EventArgs.Empty);
    }
}
